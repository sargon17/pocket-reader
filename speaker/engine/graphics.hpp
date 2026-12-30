// The sound decoder on the graphics chip, with Vulkan. The arithmetic is in the .comp files.
#pragma once
#include <immintrin.h>
#include <vulkan/vulkan.h>

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <functional>
#include <stdexcept>
#include <string>
#include <vector>

class Graphics {
public:
  static constexpr int STEPS = 128, TILES = 16, INPUT = 512, SAMPLES = 120; // a tile is a stretch of sound; a step is 120 samples
  static constexpr int BEFORE = 8;                                          // rows of the tile before its first step
  static constexpr int ROOM = 8192;                                         // steps of whole sentences, for the layers that look far back

  /** Outputs o, for the input i of a row. */
  using Weights = std::function<float(int o, int i)>;

  struct Tile { int step, rows, before, unused; }; // its steps in the whole sentences, and how many of the steps ahead belong to it

  Graphics() {
    const VkApplicationInfo app{VK_STRUCTURE_TYPE_APPLICATION_INFO, nullptr, "pocket-reader", 1, nullptr, 0, VK_API_VERSION_1_2};
    VkInstanceCreateInfo create{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
    create.pApplicationInfo = &app;
    check(vkCreateInstance(&create, nullptr, &instance), "no Vulkan");
    uint32_t n = 0;
    vkEnumeratePhysicalDevices(instance, &n, nullptr);
    std::vector<VkPhysicalDevice> all(n);
    vkEnumeratePhysicalDevices(instance, &n, all.data());
    for (auto one : all) {
      VkPhysicalDeviceVulkan12Features f12{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
      VkPhysicalDeviceVulkan11Features f11{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES, &f12};
      VkPhysicalDeviceFeatures2 f{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, &f11};
      VkPhysicalDeviceProperties about;
      vkGetPhysicalDeviceProperties(one, &about);
      vkGetPhysicalDeviceFeatures2(one, &f);
      if (about.deviceType == VK_PHYSICAL_DEVICE_TYPE_CPU || !f12.shaderFloat16 || !f11.storageBuffer16BitAccess) continue;
      physical = one, name = about.deviceName;
      break;
    }
    if (!physical) throw std::runtime_error("no graphics chip with half precision");
    vkGetPhysicalDeviceMemoryProperties(physical, &memory);
    vkGetPhysicalDeviceQueueFamilyProperties(physical, &n, nullptr);
    std::vector<VkQueueFamilyProperties> families(n);
    vkGetPhysicalDeviceQueueFamilyProperties(physical, &n, families.data());
    // A family only for computing leaves the one that draws the screen alone.
    uint32_t family = n;
    for (uint32_t i = 0; i < n; i++) if (families[i].queueFlags & VK_QUEUE_COMPUTE_BIT && (family == n || !(families[i].queueFlags & VK_QUEUE_GRAPHICS_BIT))) family = i;
    if (family == n) throw std::runtime_error("no queue for computing");
    const float first = 1;
    VkDeviceQueueCreateInfo queues{VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, nullptr, 0, family, 1, &first};
    VkPhysicalDeviceVulkan12Features f12{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
    f12.shaderFloat16 = VK_TRUE;
    VkPhysicalDeviceVulkan11Features f11{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES, &f12};
    f11.storageBuffer16BitAccess = VK_TRUE;
    VkDeviceCreateInfo make{VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, &f11};
    make.queueCreateInfoCount = 1, make.pQueueCreateInfos = &queues;
    check(vkCreateDevice(physical, &make, nullptr, &device), "device");
    vkGetDeviceQueue(device, family, 0, &queue);

    static const uint32_t layerCode[] =
#include "layer.inc"
        , normCode[] =
#include "norm.inc"
        , turnCode[] =
#include "turn.inc"
        , attendCode[] =
#include "attend.inc"
        , cutCode[] =
#include "cut.inc"
        ;
    layerShader = load(layerCode, sizeof layerCode), normShader = load(normCode, sizeof normCode);
    turnShader = load(turnCode, sizeof turnCode), attendShader = load(attendCode, sizeof attendCode);
    const VkShaderModule cutShader = load(cutCode, sizeof cutCode);
    VkDescriptorSetLayoutBinding bindings[4];
    for (uint32_t i = 0; i < 4; i++) bindings[i] = {i, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1, VK_SHADER_STAGE_COMPUTE_BIT, nullptr};
    const VkDescriptorSetLayoutCreateInfo setInfo{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO, nullptr, 0, 4, bindings};
    check(vkCreateDescriptorSetLayout(device, &setInfo, nullptr, &setLayout), "layout");
    const VkPipelineLayoutCreateInfo layoutInfo{VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO, nullptr, 0, 1, &setLayout, 0, nullptr};
    check(vkCreatePipelineLayout(device, &layoutInfo, nullptr, &layout), "layout");
    const VkDescriptorPoolSize size{VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 64 * 4};
    const VkDescriptorPoolCreateInfo poolInfo{VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, nullptr, 0, 64, 1, &size};
    check(vkCreateDescriptorPool(device, &poolInfo, nullptr, &sets), "sets");
    const VkCommandPoolCreateInfo commandInfo{VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, nullptr, VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT, family};
    check(vkCreateCommandPool(device, &commandInfo, nullptr, &commands), "commands");
    const VkFenceCreateInfo fenceInfo{VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
    check(vkCreateFence(device, &fenceInfo, nullptr, &fence), "fence");
    const VkCommandBufferAllocateInfo one{VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, nullptr, commands, VK_COMMAND_BUFFER_LEVEL_PRIMARY, 1};
    check(vkAllocateCommandBuffers(device, &one, &work), "commands");
    input = buffer(size_t(ROOM) * INPUT, true);
    tiles = buffer(size_t(STEPS + BEFORE) * INPUT * TILES, false);
    starts = buffer(size_t(ROOM) * 2, true);
    places = buffer(TILES * sizeof(Tile) / 2, true);
    static_assert((STEPS + BEFORE) % 8 == 0 && sizeof(Tile) == 16);
    pass(cutShader, {input.buffer, places.buffer, tiles.buffer, tiles.buffer}, false, (STEPS + BEFORE) / 8, INPUT / 32, {ROOM, STEPS + BEFORE, BEFORE, INPUT});
  }

  struct Rows { VkBuffer buffer; uint16_t* data; int rows, width, before; }; // numbers lie four channels wide, one row after the other
  Rows steps() const { return {input.buffer, input.data, ROOM, INPUT, 0}; }        // whole sentences
  Rows steps(int width) { return {buffer(size_t(ROOM) * width, false).buffer, nullptr, ROOM, width, 0}; }
  Rows source() const { return {tiles.buffer, nullptr, STEPS, INPUT, BEFORE}; }
  /** What a layer writes: `before` rows of silence, then its rows. */
  Rows rows(int count, int width) {
    const Memory m = buffer(size_t(count + BEFORE) * width * TILES, false);
    fills.push_back(m.buffer);
    return {m.buffer, nullptr, count, width, BEFORE};
  }

  /** What happens to a result: `plain` gets it before the ELU, or is added to it. */
  enum Mode : uint32_t { ELU, ELU_AND_PLAIN, ADD_THEN_ELU, SOUND, PLAIN, GELU, ADD };
  /** Adds a layer. It looks at `taps` rows of `from`, and makes `to.rows / from.rows` rows out of each. */
  void layer(const Rows& from, int taps, const Rows& to, const Rows& plain, Mode mode, const Weights& weights, const std::function<float(int)>& bias) {
    const int k = taps * from.width, n = to.width * (to.rows / from.rows), panels = (n + 7) / 8;
    const Memory w = buffer(size_t(panels) * 8 * (k + 1), true);
    std::vector<float> line(8);
    for (int p = 0; p < panels; p++) for (int i = -1; i < k; i++) {
      for (int c = 0; c < 8; c++) line[c] = p * 8 + c >= n ? 0 : i < 0 ? bias(p * 8 + c) : weights(p * 8 + c, i);
      _mm_storeu_si128(reinterpret_cast<__m128i*>(w.data + (size_t(p) * (k + 1) + i + 1) * 8), _mm256_cvtps_ph(_mm256_loadu_ps(line.data()), 0));
    }
    if (from.rows % 64) throw std::runtime_error("rows");
    const uint32_t rows = from.rows / (mode == SOUND ? 8 : 1);
    pass(layerShader, {from.buffer, w.buffer, to.buffer, plain.buffer}, from.rows == ROOM, (panels + 7) / 8, from.rows == ROOM ? 64 : rows / 64,
         {uint32_t(taps), uint32_t(from.width), uint32_t(from.rows + from.before), uint32_t(from.before - taps + 1), uint32_t(to.width), uint32_t(to.rows / from.rows),
          uint32_t(to.rows + to.before), uint32_t(to.before), mode});
  }
  void norm(const Rows& from, const Rows& to, const std::vector<float>& scale, const std::vector<float>& shift) {
    const Memory w = buffer(size_t(from.width) * 2, true);
    for (int i = 0; i < from.width; i++) w.data[i] = _cvtss_sh(scale[i], 0), w.data[from.width + i] = _cvtss_sh(shift[i], 0);
    pass(normShader, {from.buffer, w.buffer, to.buffer, to.buffer}, true, 0, 64, {uint32_t(from.width), ROOM});
  }
  /** `from` has the queries, keys and values. */
  void attend(const Rows& from, const Rows& to) {
    if (!turned.buffer) turned = buffer(size_t(ROOM) * from.width, false);
    pass(turnShader, {from.buffer, starts.buffer, turned.buffer, turned.buffer}, true, 2, 8, {ROOM});
    pass(attendShader, {turned.buffer, starts.buffer, to.buffer, to.buffer}, true, 1, 16, {ROOM});
  }
  Rows sound() {
    output = buffer(size_t(STEPS) * SAMPLES * TILES, true, true);
    return {output.buffer, output.data, STEPS * SAMPLES, 1, 0};
  }
  /** After the last layer. */
  void finish() {
    begin();
    for (VkBuffer b : fills) vkCmdFillBuffer(work, b, 0, VK_WHOLE_SIZE, 0);
    submit();
  }

  /** 8 steps of a sentence that starts at the step `start`. */
  void put(int row, int start, const float* x) {
    for (int r = row; r < row + 8; r++) reinterpret_cast<uint32_t*>(starts.data)[r] = start;
    for (int d = 0; d < INPUT; d += 4) {
      alignas(64) uint16_t line[32]; // written whole: this memory has no cache
      for (int r = 0; r < 8; r++) _mm_storel_epi64(reinterpret_cast<__m128i*>(line + r * 4), _mm_cvtps_ph(_mm_loadu_ps(x + size_t(r) * INPUT + d), 0));
      memcpy(input.data + (size_t(d) / 4 * ROOM + row) * 4, line, sizeof line);
    }
  }
  /** The layers for whole sentences, on the first `rows` steps. */
  void look(int rows) {
    for (int row = rows; row % 64; row++) reinterpret_cast<uint32_t*>(starts.data)[row] = row;
    begin();
    for (const Pass& p : passes) if (p.whole) {
      const uint32_t groups = (rows + p.y - 1) / p.y;
      run(p, p.x ? p.x : groups, p.x ? groups : 1, 1);
    }
    submit();
  }
  /** The layers for tiles. */
  void run(const Tile* list, int count) {
    memcpy(places.data, list, count * sizeof(Tile));
    begin();
    for (const Pass& p : passes) if (!p.whole) run(p, p.x, p.y, count);
    submit();
  }
  void get(int tile, int from, int count, float* to) const {
    const uint16_t* s = output.data + size_t(tile) * STEPS * SAMPLES + from;
    for (int i = 0; i < count; i += 8) _mm256_storeu_ps(to + i, _mm256_cvtph_ps(_mm_loadu_si128(reinterpret_cast<const __m128i*>(s + i))));
  }
  std::string name;

private:
  struct Memory { VkBuffer buffer = nullptr; uint16_t* data = nullptr; };
  struct Pass { VkPipeline pipeline; VkDescriptorSet set; bool whole; uint32_t x, y; }; // whole: y is the rows of a group, and x 0 means one row each
  VkInstance instance;
  VkPhysicalDevice physical = nullptr;
  VkPhysicalDeviceMemoryProperties memory;
  VkDevice device;
  VkQueue queue;
  VkShaderModule layerShader, normShader, turnShader, attendShader;
  VkDescriptorSetLayout setLayout;
  VkPipelineLayout layout;
  VkDescriptorPool sets;
  VkCommandPool commands;
  VkFence fence;
  Memory input, tiles, starts, places, turned, output;
  std::vector<Pass> passes;
  std::vector<VkBuffer> fills;
  VkCommandBuffer work;

  static void check(VkResult result, const char* what) { if (result != VK_SUCCESS) throw std::runtime_error(std::string("graphics: ") + what + " " + std::to_string(result)); }

  /** Room for `n` half numbers. */
  Memory buffer(size_t n, bool ours, bool read = false) {
    Memory m;
    const VkBufferCreateInfo info{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, nullptr, 0, (n * 2 + 15) / 16 * 16, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT, VK_SHARING_MODE_EXCLUSIVE, 0, nullptr};
    check(vkCreateBuffer(device, &info, nullptr, &m.buffer), "buffer");
    VkMemoryRequirements needs;
    vkGetBufferMemoryRequirements(device, m.buffer, &needs);
    const VkMemoryPropertyFlags host = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    const VkMemoryPropertyFlags must = ours ? host : 0, best = must | (read ? VK_MEMORY_PROPERTY_HOST_CACHED_BIT : VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
    VkDeviceMemory place = nullptr;
    for (VkMemoryPropertyFlags wanted : {best, must}) for (uint32_t i = 0; i < memory.memoryTypeCount && !place; i++) {
      if (!(needs.memoryTypeBits >> i & 1) || (memory.memoryTypes[i].propertyFlags & wanted) != wanted) continue;
      const VkMemoryAllocateInfo allocate{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, nullptr, needs.size, i};
      if (vkAllocateMemory(device, &allocate, nullptr, &place) != VK_SUCCESS) place = nullptr;
    }
    if (!place) throw std::runtime_error("graphics: memory");
    check(vkBindBufferMemory(device, m.buffer, place, 0), "memory");
    if (ours) {
      check(vkMapMemory(device, place, 0, VK_WHOLE_SIZE, 0, reinterpret_cast<void**>(&m.data)), "memory");
      memset(m.data, 0, n * 2);
    }
    return m;
  }
  VkShaderModule load(const uint32_t* code, size_t size) const {
    VkShaderModule made;
    const VkShaderModuleCreateInfo info{VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, nullptr, 0, size, code};
    check(vkCreateShaderModule(device, &info, nullptr, &made), "shader");
    return made;
  }
  void pass(VkShaderModule shader, const std::vector<VkBuffer>& of, bool whole, uint32_t x, uint32_t y, const std::vector<uint32_t>& constants) {
    std::vector<VkSpecializationMapEntry> entries;
    for (uint32_t i = 0; i < constants.size(); i++) entries.push_back({i, i * 4, 4});
    const VkSpecializationInfo special{uint32_t(entries.size()), entries.data(), constants.size() * 4, constants.data()};
    VkComputePipelineCreateInfo info{VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO};
    info.stage = {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, nullptr, 0, VK_SHADER_STAGE_COMPUTE_BIT, shader, "main", &special};
    info.layout = layout;
    Pass made{nullptr, nullptr, whole, x, y};
    check(vkCreateComputePipelines(device, nullptr, 1, &info, nullptr, &made.pipeline), "pipeline");
    const VkDescriptorSetAllocateInfo allocate{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO, nullptr, sets, 1, &setLayout};
    check(vkAllocateDescriptorSets(device, &allocate, &made.set), "set");
    VkDescriptorBufferInfo buffers[4];
    VkWriteDescriptorSet writes[4];
    for (uint32_t i = 0; i < 4; i++) {
      buffers[i] = {of[i], 0, VK_WHOLE_SIZE};
      writes[i] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, nullptr, made.set, i, 0, 1, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, nullptr, &buffers[i], nullptr};
    }
    vkUpdateDescriptorSets(device, 4, writes, 0, nullptr);
    passes.push_back(made);
  }
  void begin() {
    const VkCommandBufferBeginInfo info{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, nullptr, VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT, nullptr};
    check(vkBeginCommandBuffer(work, &info), "commands");
  }
  void run(const Pass& p, uint32_t x, uint32_t y, uint32_t z) {
    vkCmdBindPipeline(work, VK_PIPELINE_BIND_POINT_COMPUTE, p.pipeline);
    vkCmdBindDescriptorSets(work, VK_PIPELINE_BIND_POINT_COMPUTE, layout, 0, 1, &p.set, 0, nullptr);
    vkCmdDispatch(work, x, y, z);
    barrier();
  }
  void barrier() {
    const VkMemoryBarrier all{VK_STRUCTURE_TYPE_MEMORY_BARRIER, nullptr, VK_ACCESS_MEMORY_WRITE_BIT, VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT};
    const VkPipelineStageFlags work = VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_TRANSFER_BIT;
    vkCmdPipelineBarrier(this->work, work, work | VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &all, 0, nullptr, 0, nullptr);
  }
  void submit() {
    check(vkEndCommandBuffer(work), "commands");
    VkSubmitInfo info{VK_STRUCTURE_TYPE_SUBMIT_INFO};
    info.commandBufferCount = 1, info.pCommandBuffers = &work;
    check(vkResetFences(device, 1, &fence), "fence");
    check(vkQueueSubmit(queue, 1, &info, fence), "submit");
    check(vkWaitForFences(device, 1, &fence, VK_TRUE, 10'000'000'000), "wait");
  }
};
