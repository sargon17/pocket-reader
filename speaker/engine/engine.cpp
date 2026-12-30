// Pocket TTS for a computer with AVX2, built to speak many sentences at once.
//
// The model's weights are far larger than the CPU's cache, so the time of one sentence is mostly the time to read them from
// memory, once for every 80 ms of speech. Here all sentences take that step together and share one read of the weights, and
// of the voice they all start from. Finished sentences become sound in slices that fit the cache, on every core.
//
//   engine <weights from tools/voice_weights.py> [threads]
//   in, a line each:  <key> <urgency> <frames after the end> <token,token,…>
//                     <key> <urgency>      it became more urgent
//   out:              <key> <samples>\n and the samples, float32 at 24 kHz; no samples when it cannot be spoken
// Urgency 0 is for someone who waits in silence, 1 to 9 for what a listener hears next, and more for the rest. While there is
// something urgent, only that goes on.
#include <immintrin.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <fstream>
#include <functional>
#include <iostream>
#include <map>
#include <memory>
#include <mutex>
#include <random>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include "graphics.hpp"

using std::max, std::min, std::string, std::vector;
constexpr int LAYERS = 6, WIDTH = 1024, HEADS = 16, HEAD = 64, INNER = 4096, LATENT = 32;
constexpr int ROWS = 64, OWN = 512;      // sentences at once, and the longest one: tokens and frames
constexpr int PREFILL = 96;              // new sentences join while the others go on, about this many tokens at a time
constexpr int LONGEST = 256;             // tokens of a sentence
constexpr int FLOW = 512, FLOW_BLOCKS = 6;
constexpr int MIMI = 512, MIMI_LAYERS = 2, MIMI_HEADS = 8, MIMI_INNER = 2048, CONTEXT = 250, STEPS = 16;
constexpr float TEMPERATURE = 0.3f, END = -4;
constexpr int LEAST_FRAMES = 6;

// ---------------------------------------------------------------- threads

/** Runs the parts of a job on all threads. Parts are short, so threads wait awake for a moment before they sleep. */
class Pool {
  vector<std::thread> threads;
  std::atomic<int> turn{0}, next{0}, busy{0};
  int parts = 0;
  void (*call)(void*, int) = nullptr;
  void* what = nullptr;
  void work() { for (int i; (i = next.fetch_add(1)) < parts;) call(what, i); }
public:
  const int size;
  explicit Pool(int n) : size(n) {
    for (int t = 1; t < n; t++) threads.emplace_back([this] {
      for (int seen = 0;;) {
        for (int spin = 0; turn.load(std::memory_order_acquire) == seen; spin++) if (spin < 4000) _mm_pause(); else turn.wait(seen);
        seen = turn.load();
        work();
        busy.fetch_sub(1, std::memory_order_release);
      }
    });
    for (auto& t : threads) t.detach();
  }
  template <class F> void run(int n, F&& f) {
    if (n <= 0) return;
    if (n == 1) return f(0);
    parts = n;
    what = &f;
    call = [](void* f, int i) { (*static_cast<std::remove_reference_t<F>*>(f))(i); };
    next = 0;
    busy = size - 1;
    turn.fetch_add(1);
    turn.notify_all();
    work();
    for (int spin = 0; busy.load(std::memory_order_acquire);) if (++spin < 20000) _mm_pause(); else std::this_thread::yield();
  }
};
static Pool* pool;

template <class T> struct Memory { // aligned, not cleared page by page before it is used
  T* data = nullptr;
  Memory() = default;
  explicit Memory(size_t n) { alloc(n); }
  void alloc(size_t n) { free(data); data = static_cast<T*>(aligned_alloc(64, (n * sizeof(T) + 63) / 64 * 64)); }
  Memory(Memory&& o) noexcept : data(o.data) { o.data = nullptr; }
  Memory& operator=(Memory&& o) noexcept { std::swap(data, o.data); return *this; }
  ~Memory() { free(data); }
  T* operator+(size_t i) const { return data + i; }
  T& operator[](size_t i) const { return data[i]; }
};

// ---------------------------------------------------------------- arithmetic

static inline __m256 exp8(__m256 x) {
  x = _mm256_max_ps(_mm256_min_ps(x, _mm256_set1_ps(88.f)), _mm256_set1_ps(-87.f));
  __m256 n = _mm256_round_ps(_mm256_mul_ps(x, _mm256_set1_ps(1.44269504f)), _MM_FROUND_TO_NEAREST_INT | _MM_FROUND_NO_EXC);
  __m256 r = _mm256_fnmadd_ps(n, _mm256_set1_ps(0.693359375f), x);
  r = _mm256_fnmadd_ps(n, _mm256_set1_ps(-2.12194440e-4f), r);
  __m256 y = _mm256_set1_ps(1.9875691500e-4f);
  for (float c : {1.3981999507e-3f, 8.3334519073e-3f, 4.1665795894e-2f, 1.6666665459e-1f, 5.0000001201e-1f, 1.f, 1.f}) y = _mm256_fmadd_ps(y, r, _mm256_set1_ps(c));
  return _mm256_mul_ps(y, _mm256_castsi256_ps(_mm256_slli_epi32(_mm256_add_epi32(_mm256_cvtps_epi32(n), _mm256_set1_epi32(127)), 23)));
}
static void elu(float* x, int n) { // n is a multiple of 8
  for (int i = 0; i < n; i += 8) {
    __m256 v = _mm256_loadu_ps(x + i);
    if (!_mm256_movemask_ps(v)) continue;
    _mm256_storeu_ps(x + i, _mm256_blendv_ps(v, _mm256_sub_ps(exp8(v), _mm256_set1_ps(1)), v));
  }
}
static void gelu(float* x, int n) { // the tanh form
  for (int i = 0; i < n; i += 8) {
    __m256 v = _mm256_loadu_ps(x + i);
    __m256 u = _mm256_mul_ps(_mm256_set1_ps(2 * 0.7978845608f), _mm256_fmadd_ps(_mm256_mul_ps(_mm256_mul_ps(v, v), v), _mm256_set1_ps(0.044715f), v));
    // (1 + tanh(u/2)) / 2 = 1 / (1 + exp(-u))
    __m256 gate = _mm256_div_ps(_mm256_set1_ps(1), _mm256_add_ps(_mm256_set1_ps(1), exp8(_mm256_sub_ps(_mm256_setzero_ps(), u))));
    _mm256_storeu_ps(x + i, _mm256_mul_ps(v, gate));
  }
}
static void silu(const float* x, float* y, int n) {
  for (int i = 0; i < n; i += 8) {
    __m256 v = _mm256_loadu_ps(x + i);
    _mm256_storeu_ps(y + i, _mm256_div_ps(v, _mm256_add_ps(_mm256_set1_ps(1), exp8(_mm256_sub_ps(_mm256_setzero_ps(), v)))));
  }
}
static inline float sum8(__m256 v) {
  __m128 a = _mm_add_ps(_mm256_castps256_ps128(v), _mm256_extractf128_ps(v, 1));
  a = _mm_add_ps(a, _mm_movehl_ps(a, a));
  return _mm_cvtss_f32(_mm_add_ss(a, _mm_shuffle_ps(a, a, 1)));
}
/** Layer norm. `scale` and `shift` may be null. */
static void normalize(const float* x, float* y, int n, const float* scale, const float* shift, float eps) {
  __m256 s = _mm256_setzero_ps(), q = s;
  for (int i = 0; i < n; i += 8) s = _mm256_add_ps(s, _mm256_loadu_ps(x + i));
  const __m256 mean = _mm256_set1_ps(sum8(s) / n);
  for (int i = 0; i < n; i += 8) { __m256 d = _mm256_sub_ps(_mm256_loadu_ps(x + i), mean); q = _mm256_fmadd_ps(d, d, q); }
  const __m256 by = _mm256_set1_ps(1 / std::sqrt(sum8(q) / n + eps));
  for (int i = 0; i < n; i += 8) {
    __m256 v = _mm256_mul_ps(_mm256_sub_ps(_mm256_loadu_ps(x + i), mean), by);
    if (scale) v = _mm256_fmadd_ps(v, _mm256_loadu_ps(scale + i), _mm256_loadu_ps(shift + i));
    _mm256_storeu_ps(y + i, v);
  }
}

/** Weights in float: 16 outputs side by side, for each input. */
struct Floats {
  int n = 0, k = 0, panels = 0;
  Memory<float> w;
  void set(int outputs, int inputs, const std::function<float(int, int)>& at) {
    n = outputs, k = inputs, panels = (n + 15) / 16;
    w.alloc(size_t(panels) * 16 * k);
    for (int p = 0; p < panels; p++) for (int j = 0; j < k; j++) for (int c = 0; c < 16; c++) w[(size_t(p) * k + j) * 16 + c] = p * 16 + c < n ? at(p * 16 + c, j) : 0;
  }
};

template <int R> static inline void kernel(const float* a, int lda, int k, const float* w, float* c, int ldc) {
  __m256 lo[R], hi[R];
  for (int r = 0; r < R; r++) lo[r] = _mm256_loadu_ps(c + r * ldc), hi[r] = _mm256_loadu_ps(c + r * ldc + 8);
  for (int j = 0; j < k; j++, w += 16) {
    const __m256 w0 = _mm256_load_ps(w), w1 = _mm256_load_ps(w + 8);
#pragma GCC unroll 6
    for (int r = 0; r < R; r++) {
      const __m256 x = _mm256_broadcast_ss(a + r * lda + j);
      lo[r] = _mm256_fmadd_ps(x, w0, lo[r]);
      hi[r] = _mm256_fmadd_ps(x, w1, hi[r]);
    }
  }
  for (int r = 0; r < R; r++) _mm256_storeu_ps(c + r * ldc, lo[r]), _mm256_storeu_ps(c + r * ldc + 8, hi[r]);
}

/** c += a · w, for `m` rows. Rows of `a` and `c` may overlap: that is how a convolution becomes a matrix product. */
static void multiply(const float* a, int lda, int m, const float* w, int k, int panels, float* c, int ldc) {
  for (int from = 0; from < k; from += 256) {
    const int part = min(256, k - from);
    for (int p = 0; p < panels; p++) {
      const float* weights = w + (size_t(p) * k + from) * 16;
      int r = 0;
      for (; r + 6 <= m; r += 6) kernel<6>(a + size_t(r) * lda + from, lda, part, weights, c + size_t(r) * ldc + p * 16, ldc);
      const float* rest = a + size_t(r) * lda + from;
      float* to = c + size_t(r) * ldc + p * 16;
      switch (m - r) {
        case 5: kernel<5>(rest, lda, part, weights, to, ldc); break;
        case 4: kernel<4>(rest, lda, part, weights, to, ldc); break;
        case 3: kernel<3>(rest, lda, part, weights, to, ldc); break;
        case 2: kernel<2>(rest, lda, part, weights, to, ldc); break;
        case 1: kernel<1>(rest, lda, part, weights, to, ldc); break;
      }
    }
  }
}

/** Weights in 8 bits with a scale for each output. 16 outputs side by side, for each 4 inputs. */
struct Bytes {
  int n = 0, k = 0, panels = 0;
  Memory<int8_t> w;
  vector<float> scale, bias;
  void set(int outputs, int inputs, const float* from) {
    n = outputs, k = inputs, panels = n / 16;
    if (n % 16 || k % 4) throw std::runtime_error("size");
    w.alloc(size_t(n) * k);
    scale.resize(n);
    for (int o = 0; o < n; o++) {
      float top = 1e-9f;
      for (int j = 0; j < k; j++) top = max(top, std::fabs(from[size_t(o) * k + j]));
      scale[o] = top / 127;
      for (int j = 0; j < k; j++) w[size_t(o / 16) * k * 16 + j / 4 * 64 + o % 16 * 4 + j % 4] = int8_t(std::lrint(from[size_t(o) * k + j] / scale[o]));
    }
  }
};

/** One row of inputs in 8 bits. Returns its scale. */
static float quantize(const float* x, int8_t* y, int n) {
  __m256 top = _mm256_setzero_ps();
  const __m256 positive = _mm256_castsi256_ps(_mm256_set1_epi32(0x7fffffff));
  for (int i = 0; i < n; i += 8) top = _mm256_max_ps(top, _mm256_and_ps(positive, _mm256_loadu_ps(x + i)));
  alignas(32) float t[8];
  _mm256_store_ps(t, top);
  const float scale = max(*std::max_element(t, t + 8), 1e-9f) / 127;
  const __m256 by = _mm256_set1_ps(1 / scale);
  const __m256i order = _mm256_setr_epi32(0, 4, 1, 5, 2, 6, 3, 7);
  auto four = [&](int i) { return _mm256_cvtps_epi32(_mm256_mul_ps(by, _mm256_loadu_ps(x + i))); };
  for (int i = 0; i < n; i += 32) {
    __m256i a = _mm256_packs_epi32(four(i), four(i + 8)), b = _mm256_packs_epi32(four(i + 16), four(i + 24));
    _mm256_storeu_si256((__m256i*)(y + i), _mm256_permutevar8x32_epi32(_mm256_packs_epi16(a, b), order));
  }
  return scale;
}

template <int R> static inline void kernel8(const int8_t* a, int lda, int fours, const int8_t* w, int32_t* c) {
  __m256i lo[R], hi[R];
  const __m256i ones = _mm256_set1_epi16(1);
  for (int r = 0; r < R; r++) lo[r] = _mm256_load_si256((__m256i*)(c + r * 16)), hi[r] = _mm256_load_si256((__m256i*)(c + r * 16 + 8));
  for (int j = 0; j < fours; j++, w += 64) {
    const __m256i w0 = _mm256_load_si256((const __m256i*)w), w1 = _mm256_load_si256((const __m256i*)(w + 32));
#pragma GCC unroll 4
    for (int r = 0; r < R; r++) {
      int32_t four;
      memcpy(&four, a + r * lda + j * 4, 4);
      const __m256i x = _mm256_set1_epi32(four), size = _mm256_abs_epi8(x); // at most 127, so pairs fit in 16 bits
      lo[r] = _mm256_add_epi32(lo[r], _mm256_madd_epi16(_mm256_maddubs_epi16(size, _mm256_sign_epi8(w0, x)), ones));
      hi[r] = _mm256_add_epi32(hi[r], _mm256_madd_epi16(_mm256_maddubs_epi16(size, _mm256_sign_epi8(w1, x)), ones));
    }
  }
  for (int r = 0; r < R; r++) _mm256_store_si256((__m256i*)(c + r * 16), lo[r]), _mm256_store_si256((__m256i*)(c + r * 16 + 8), hi[r]);
}

/** y = x · w + bias for `m` rows of 8-bit inputs, outputs of the panels from..to. */
static void multiply(const int8_t* x, const float* scales, int m, const Bytes& w, int from, int to, float* y) {
  alignas(64) int32_t sums[LONGEST + ROWS + 64][16];
  for (int p = from; p < to; p++) {
    memset(sums, 0, size_t(m) * 64);
    for (int start = 0; start < w.k; start += 1024) {
      const int fours = min(1024, w.k - start) / 4;
      const int8_t *weights = w.w + (size_t(p) * w.k + start) * 16, *a = x + start;
      int r = 0;
      for (; r + 4 <= m; r += 4) kernel8<4>(a + size_t(r) * w.k, w.k, fours, weights, sums[r]);
      if (m - r == 3) kernel8<3>(a + size_t(r) * w.k, w.k, fours, weights, sums[r]);
      if (m - r == 2) kernel8<2>(a + size_t(r) * w.k, w.k, fours, weights, sums[r]);
      if (m - r == 1) kernel8<1>(a + size_t(r) * w.k, w.k, fours, weights, sums[r]);
    }
    for (int r = 0; r < m; r++) for (int c = 0; c < 16; c++) {
      const int o = p * 16 + c;
      y[size_t(r) * w.n + o] = sums[r][c] * scales[r] * w.scale[o] + (w.bias.empty() ? 0 : w.bias[o]);
    }
  }
}

// ---------------------------------------------------------------- attention

/** Turns the pairs of a query or key by its position. */
struct Turns {
  vector<float> c, s;
  explicit Turns(int positions) : c(positions * HEAD / 2), s(positions * HEAD / 2) {
    for (int p = 0; p < positions; p++) for (int i = 0; i < HEAD / 2; i++) {
      const double angle = p * std::exp(i * -std::log(10000.0) * 2 / HEAD);
      c[p * HEAD / 2 + i] = std::cos(angle), s[p * HEAD / 2 + i] = std::sin(angle);
    }
  }
  void turn(float* x, int position) const {
    const float *co = &c[position * HEAD / 2], *si = &s[position * HEAD / 2];
    for (int i = 0; i < HEAD / 2; i++) {
      const float a = x[2 * i], b = x[2 * i + 1];
      x[2 * i] = a * co[i] - b * si[i], x[2 * i + 1] = a * si[i] + b * co[i];
    }
  }
};

using Half = uint16_t; // half the bits, so half the time to read them from memory
static inline __m256 load8(const float* x) { return _mm256_load_ps(x); }
static inline __m256 load8(const Half* x) { return _mm256_cvtph_ps(_mm_load_si128(reinterpret_cast<const __m128i*>(x))); }
static inline void store(float* to, float x) { *to = x; }
static inline void store(Half* to, float x) { *to = _cvtss_sh(x, 0); }

/** Keys lie 16 positions side by side, so a query meets 16 at once. Values lie one after the other. */
template <class T> static inline void putKey(T* keys, int position, const float* key) {
  T* to = keys + position / 16 * 16 * HEAD + position % 16;
  for (int d = 0; d < HEAD; d++) store(to + d * 16, key[d]);
}
template <class T> static void meet(const float* q, const T* keys, int panels, float* scores) {
  int p = 0;
  for (; p + 4 <= panels; p += 4) {
    __m256 s[8];
    for (auto& v : s) v = _mm256_setzero_ps();
    const T* k = keys + p * 16 * HEAD;
    for (int d = 0; d < HEAD; d++) {
      const __m256 x = _mm256_broadcast_ss(q + d);
#pragma GCC unroll 4
      for (int i = 0; i < 4; i++) {
        s[2 * i] = _mm256_fmadd_ps(x, load8(k + (i * HEAD + d) * 16), s[2 * i]);
        s[2 * i + 1] = _mm256_fmadd_ps(x, load8(k + (i * HEAD + d) * 16 + 8), s[2 * i + 1]);
      }
    }
    for (int i = 0; i < 8; i++) _mm256_storeu_ps(scores + p * 16 + i * 8, s[i]);
  }
  for (; p < panels; p++) {
    __m256 a = _mm256_setzero_ps(), b = a;
    for (int d = 0; d < HEAD; d++) {
      const __m256 x = _mm256_broadcast_ss(q + d);
      a = _mm256_fmadd_ps(x, load8(keys + (p * HEAD + d) * 16), a), b = _mm256_fmadd_ps(x, load8(keys + (p * HEAD + d) * 16 + 8), b);
    }
    _mm256_storeu_ps(scores + p * 16, a), _mm256_storeu_ps(scores + p * 16 + 8, b);
  }
}
/** Scores to shares that add up to 1. There is room for 7 more numbers behind the last. */
static void shares(float* s, int n) {
  for (int i = n; i % 8; i++) s[i] = -1e30f;
  __m256 top = _mm256_set1_ps(-1e30f), sum = _mm256_setzero_ps();
  const __m256 by = _mm256_set1_ps(1.f / 8); // 1 / sqrt(HEAD)
  for (int i = 0; i < n; i += 8) top = _mm256_max_ps(top, _mm256_loadu_ps(s + i));
  alignas(32) float t[8];
  _mm256_store_ps(t, top);
  top = _mm256_set1_ps(*std::max_element(t, t + 8));
  for (int i = 0; i < n; i += 8) {
    __m256 e = exp8(_mm256_mul_ps(by, _mm256_sub_ps(_mm256_loadu_ps(s + i), top)));
    sum = _mm256_add_ps(sum, e);
    _mm256_storeu_ps(s + i, e);
  }
  const __m256 whole = _mm256_set1_ps(1 / sum8(sum));
  for (int i = 0; i < n; i += 8) _mm256_storeu_ps(s + i, _mm256_mul_ps(whole, _mm256_loadu_ps(s + i)));
}
template <class T> static void collect(const float* share, const T* values, int n, float* out) {
  __m256 s[8];
  for (int i = 0; i < 8; i++) s[i] = _mm256_loadu_ps(out + i * 8);
  for (int p = 0; p < n; p++, values += HEAD) {
    const __m256 x = _mm256_broadcast_ss(share + p);
#pragma GCC unroll 8
    for (int i = 0; i < 8; i++) s[i] = _mm256_fmadd_ps(x, load8(values + i * 8), s[i]);
  }
  for (int i = 0; i < 8; i++) _mm256_storeu_ps(out + i * 8, s[i]);
}

// ---------------------------------------------------------------- the model

struct Tensor { vector<int> size; vector<float> data; };
struct File {
  std::map<string, Tensor> all;
  explicit File(const char* path) {
    std::ifstream in(path, std::ios::binary);
    for (string line; std::getline(in, line);) {
      std::istringstream words(line);
      string name;
      words >> name;
      Tensor t;
      size_t n = 1;
      for (int d; words >> d; n *= d) t.size.push_back(d);
      t.data.resize(n);
      if (!in.read(reinterpret_cast<char*>(t.data.data()), n * 4)) throw std::runtime_error("The weights file is cut off");
      all[name] = std::move(t);
    }
    if (all.empty()) throw std::runtime_error(string("No weights in ") + path);
  }
  const Tensor& operator[](const string& name) const {
    auto found = all.find(name);
    if (found == all.end()) throw std::runtime_error("No weights called " + name);
    return found->second;
  }
  bool has(const string& name) const { return all.count(name); }
  void bytes(const string& name, Bytes& to) const {
    const Tensor& t = (*this)[name];
    to.set(t.size[0], t.size[1], t.data.data());
    if (has(name + ".bias")) to.bias = (*this)[name + ".bias"].data;
  }
};
struct Layer {
  Bytes in, out, up, down;
  vector<float> norm1, shift1, norm2, shift2, scale1, scale2;
  void load(const File& f, const string& name) {
    f.bytes(name + ".in", in), f.bytes(name + ".out", out), f.bytes(name + ".linear1", up), f.bytes(name + ".linear2", down);
    norm1 = f[name + ".norm1"].data, shift1 = f[name + ".norm1.bias"].data, norm2 = f[name + ".norm2"].data, shift2 = f[name + ".norm2.bias"].data;
    if (f.has(name + ".layer_scale_1")) scale1 = f[name + ".layer_scale_1"].data, scale2 = f[name + ".layer_scale_2"].data;
  }
};

/** y = x · w for all rows, on all threads. */
static void linear(const float* x, int m, const Bytes& w, float* y) {
  static Memory<int8_t> small(size_t(LONGEST + ROWS) * INNER);
  static float scales[LONGEST + ROWS];
  pool->run(m > 8 ? (m + 7) / 8 : 1, [&](int t) { for (int r = t * 8; r < (m > 8 ? min(m, t * 8 + 8) : m); r++) scales[r] = quantize(x + size_t(r) * w.k, small + size_t(r) * w.k, w.k); });
  const int tasks = min(w.panels, pool->size * 4);
  pool->run(tasks, [&](int t) { multiply(small.data, scales, m, w, w.panels * t / tasks, w.panels * (t + 1) / tasks, y); });
}

/** The language model: from the voice, the text and the frames so far to the next frame. */
struct Speech {
  Tensor text;
  vector<float> bos, norm, shift, eos, time;
  float eosBias;
  Floats input, flowInput;
  Layer layers[LAYERS];
  Bytes cond, a[FLOW_BLOCKS], b[FLOW_BLOCKS], ada[FLOW_BLOCKS], lastAda, last;
  vector<float> flowNorm[FLOW_BLOCKS], flowShift[FLOW_BLOCKS], flowInputBias;
  int voice = 0, voicePanels = 0;
  Memory<Half> keys, values;
  Memory<float> voiceKeys, voiceValues; // values of the voice as weights: 16 outputs side by side
  Turns turns{1024};
  Memory<float> x, y, wide, q, attended;

  explicit Speech(const File& f) {
    text = f["text"], bos = f["bos"].data, norm = f["norm"].data, shift = f["norm.bias"].data, eos = f["eos"].data, eosBias = f["eos.bias"].data[0];
    time = f["flow.time"].data;
    const auto &in = f["input"].data, &fin = f["flow.input"].data;
    input.set(WIDTH, LATENT, [&](int o, int i) { return in[o * LATENT + i]; });
    flowInput.set(FLOW, LATENT, [&](int o, int i) { return fin[o * LATENT + i]; });
    flowInputBias = f["flow.input.bias"].data;
    for (int l = 0; l < LAYERS; l++) layers[l].load(f, "lm." + std::to_string(l));
    f.bytes("flow.cond", cond), f.bytes("flow.final.ada", lastAda), f.bytes("flow.final", last);
    for (int i = 0; i < FLOW_BLOCKS; i++) {
      const string name = "flow." + std::to_string(i);
      f.bytes(name + ".a", a[i]), f.bytes(name + ".b", b[i]), f.bytes(name + ".ada", ada[i]);
      flowNorm[i] = f[name + ".norm"].data, flowShift[i] = f[name + ".norm.bias"].data;
    }
    voice = f["voice.0.k"].size[0], voicePanels = (voice + 15) / 16;
    voiceKeys.alloc(size_t(LAYERS) * HEADS * voicePanels * 16 * HEAD);
    voiceValues.alloc(size_t(LAYERS) * HEADS * voice * HEAD);
    memset(voiceKeys.data, 0, size_t(LAYERS) * HEADS * voicePanels * 16 * HEAD * 4);
    for (int l = 0; l < LAYERS; l++) {
      const auto &k = f["voice." + std::to_string(l) + ".k"].data, &v = f["voice." + std::to_string(l) + ".v"].data;
      for (int p = 0; p < voice; p++) for (int h = 0; h < HEADS; h++) {
        putKey(voiceKeys + size_t(l * HEADS + h) * voicePanels * 16 * HEAD, p, &k[size_t(p * HEADS + h) * HEAD]);
        for (int d = 0; d < HEAD; d++) voiceValues[(size_t(l * HEADS + h) * voice * HEAD) + (d / 16 * voice + p) * 16 + d % 16] = v[size_t(p * HEADS + h) * HEAD + d];
      }
    }
    keys.alloc(size_t(ROWS) * LAYERS * HEADS * OWN * HEAD), values.alloc(size_t(ROWS) * LAYERS * HEADS * OWN * HEAD);
    const size_t most = LONGEST + ROWS;
    x.alloc(most * WIDTH), y.alloc(most * WIDTH), wide.alloc(most * INNER), q.alloc(most * WIDTH), attended.alloc(most * WIDTH);
  }

  struct Item { int row, position; }; // the position after the voice

  /** One step for all items in `x`. Items of one row are in order. Leaves the last layer's normalized output in `x`. */
  void step(const vector<Item>& items) {
    const int m = items.size();
    for (int l = 0; l < LAYERS; l++) {
      const Layer& layer = layers[l];
      pool->run((m + 7) / 8, [&](int t) { for (int i = t * 8; i < min(m, t * 8 + 8); i++) normalize(x + size_t(i) * WIDTH, y + size_t(i) * WIDTH, WIDTH, layer.norm1.data(), layer.shift1.data(), 1e-5f); });
      linear(y.data, m, layer.in, wide.data);
      auto own = [&](Memory<Half>& of, int row, int h) { return of + ((size_t(row) * LAYERS + l) * HEADS + h) * OWN * HEAD; };
      pool->run((m + 3) / 4, [&](int t) {
        for (int i = t * 4; i < min(m, t * 4 + 4); i++) {
          const auto [row, position] = items[i];
          float *query = q + size_t(i) * WIDTH, *all = wide + size_t(i) * WIDTH * 3;
          memcpy(query, all, WIDTH * 4);
          for (int h = 0; h < HEADS; h++) {
            turns.turn(query + h * HEAD, voice + position);
            float* key = all + WIDTH + h * HEAD;
            turns.turn(key, voice + position);
            putKey(own(keys, row, h), position, key);
            Half* value = own(values, row, h) + position * HEAD;
            for (int d = 0; d < HEAD; d += 8) _mm_store_si128(reinterpret_cast<__m128i*>(value + d), _mm256_cvtps_ph(_mm256_loadu_ps(all + 2 * WIDTH + h * HEAD + d), 0));
          }
        }
      });
      const int groups = m > 48 ? 4 : m > 12 ? 2 : 1;
      pool->run(HEADS * groups, [&](int task) {
        const int h = task / groups, from = m * (task % groups) / groups, to = m * (task % groups + 1) / groups, n = to - from;
        if (!n) return;
        thread_local Memory<float> scores(size_t(LONGEST + ROWS) * 1024), old(size_t(LONGEST + ROWS) * 1024);
        const int across = voicePanels * 16;
        memset(old.data, 0, size_t(n) * across * 4);
        multiply(q + size_t(from) * WIDTH + h * HEAD, WIDTH, n, voiceKeys + size_t(l * HEADS + h) * across * HEAD, HEAD, voicePanels, old.data, across);
        for (int i = 0; i < n; i++) {
          const auto [row, position] = items[from + i];
          float *s = scores + size_t(i) * 1024, *out = attended + size_t(from + i) * WIDTH + h * HEAD;
          memcpy(s, old + size_t(i) * across, voice * 4);
          meet(q + size_t(from + i) * WIDTH + h * HEAD, own(keys, row, h), position / 16 + 1, s + voice);
          shares(s, voice + position + 1);
          memset(out, 0, HEAD * 4);
          collect(s + voice, own(values, row, h), position + 1, out);
        }
        multiply(scores.data, 1024, n, voiceValues + size_t(l * HEADS + h) * voice * HEAD, voice, HEAD / 16, attended + size_t(from) * WIDTH + h * HEAD, WIDTH);
      });
      linear(attended.data, m, layer.out, y.data);
      pool->run((m + 7) / 8, [&](int t) {
        for (int i = t * 8; i < min(m, t * 8 + 8); i++) {
          float *to = x + size_t(i) * WIDTH, *add = y + size_t(i) * WIDTH;
          for (int d = 0; d < WIDTH; d++) to[d] += add[d];
          normalize(to, add, WIDTH, layer.norm2.data(), layer.shift2.data(), 1e-5f);
        }
      });
      linear(y.data, m, layer.up, wide.data);
      pool->run((m + 3) / 4, [&](int t) { gelu(wide + size_t(t * 4) * INNER, (min(m, t * 4 + 4) - t * 4) * INNER); });
      linear(wide.data, m, layer.down, y.data);
      for (int i = 0; i < m; i++) for (int d = 0; d < WIDTH; d++) x[size_t(i) * WIDTH + d] += y[size_t(i) * WIDTH + d];
    }
    for (int i = 0; i < m; i++) normalize(x + size_t(i) * WIDTH, x + size_t(i) * WIDTH, WIDTH, norm.data(), shift.data(), 1e-5f);
  }

  /** From the model's output to frames: noise plus the direction the flow network gives. `states` has `m` rows. */
  void flow(const float* states, float* frames, int m) {
    static Memory<float> c(ROWS * FLOW), h(ROWS * FLOW), g(ROWS * FLOW), k(ROWS * FLOW), moves(ROWS * FLOW * 3), out(ROWS * LATENT);
    linear(states, m, cond, c.data);
    for (int i = 0; i < m; i++) {
      for (int d = 0; d < FLOW; d++) c[i * FLOW + d] += time[d];
      silu(c + i * FLOW, c + i * FLOW, FLOW);
      memcpy(h + i * FLOW, flowInputBias.data(), FLOW * 4);
    }
    multiply(frames, LATENT, m, flowInput.w.data, LATENT, flowInput.panels, h.data, FLOW);
    auto moved = [&](int parts, const float* scale, const float* shift) {
      for (int i = 0; i < m; i++) {
        const float* move = moves + i * FLOW * parts;
        normalize(h + i * FLOW, g + i * FLOW, FLOW, scale, shift, 1e-6f);
        for (int d = 0; d < FLOW; d++) g[i * FLOW + d] = g[i * FLOW + d] * (1 + move[FLOW + d]) + move[d];
      }
    };
    for (int block = 0; block < FLOW_BLOCKS; block++) {
      linear(c.data, m, ada[block], moves.data);
      moved(3, flowNorm[block].data(), flowShift[block].data());
      linear(g.data, m, a[block], k.data);
      silu(k.data, k.data, m * FLOW);
      linear(k.data, m, b[block], g.data);
      for (int i = 0; i < m; i++) for (int d = 0; d < FLOW; d++) h[i * FLOW + d] += moves[i * FLOW * 3 + 2 * FLOW + d] * g[i * FLOW + d];
    }
    linear(c.data, m, lastAda, moves.data);
    moved(2, nullptr, nullptr);
    linear(g.data, m, last, out.data);
    for (int i = 0; i < m * LATENT; i++) frames[i] += out[i];
  }
};

/** The decoder: from frames to sound. */
struct Sound {
  struct Conv { Floats w; vector<float> bias; int in, out, size; };
  vector<float> mean, std, up;
  Floats first;
  Layer layers[MIMI_LAYERS];
  Conv start, end, wider[3], resA[3], resB[3];
  std::unique_ptr<Graphics> graphics;
  static constexpr int RATIO[3] = {6, 5, 4};
  Turns turns{OWN * STEPS};

  static void load(const File& f, const string& name, Conv& c, bool transposed) {
    const Tensor& t = f[name];
    const int size = t.size[2];
    c.size = size, c.bias = f[name + ".bias"].data;
    if (transposed) {
      c.in = t.size[0], c.out = t.size[1];
      c.w.set(size * c.out, c.in, [&](int o, int i) { return t.data[(size_t(i) * c.out + o % c.out) * size + o / c.out]; });
    } else {
      c.out = t.size[0], c.in = t.size[1];
      c.w.set(c.out, size * c.in, [&](int o, int i) { return t.data[(size_t(o) * c.in + i % c.in) * size + i / c.in]; });
    }
  }
  explicit Sound(const File& f) {
    mean = f["mean"].data, std = f["std"].data, up = f["up"].data;
    const auto& w = f["up0"].data;
    first.set(MIMI, LATENT, [&](int o, int i) { return w[o * LATENT + i]; });
    for (int l = 0; l < MIMI_LAYERS; l++) layers[l].load(f, "mimi." + std::to_string(l));
    load(f, "sea.0", start, false), load(f, "sea.11", end, false);
    for (int i = 0; i < 3; i++) {
      load(f, "sea." + std::to_string(2 + 3 * i), wider[i], true);
      load(f, "sea." + std::to_string(3 + 3 * i) + ".a", resA[i], false), load(f, "sea." + std::to_string(3 + 3 * i) + ".b", resB[i], false);
    }
  }

  /** Puts the decoder on the graphics chip. Throws when there is none that can. */
  void useGraphics(const File& f) {
    using G = Graphics;
    auto chip = std::make_unique<G>();
    auto add = [&](const string& name, const G::Rows& from, const G::Rows& to, const G::Rows& plain, G::Mode mode, bool transposed) {
      const Tensor &t = f[name], &bias = f[name + ".bias"];
      const int size = t.size[2], in = from.width, out = to.width, ratio = size / 2;
      if (transposed) chip->layer(from, 2, to, plain, mode, // rows of the output come from this input row, and from the one before
        [&](int o, int i) { return t.data[(size_t(i % in) * out + o % out) * size + o / out + (i < in ? ratio : 0)]; }, [&](int o) { return bias.data[o % out]; });
      else chip->layer(from, size, to, plain, mode, [&](int o, int i) { return t.data[(size_t(o) * in + i % in) * size + i / in]; }, [&](int o) { return bias.data[o]; });
    };
    const G::Rows steps = chip->steps(), even = chip->steps(MIMI), three = chip->steps(3 * MIMI), wide = chip->steps(MIMI_INNER);
    for (int l = 0; l < MIMI_LAYERS; l++) {
      const string name = "mimi." + std::to_string(l);
      auto product = [&](const string& part, const G::Rows& from, const G::Rows& to, G::Mode mode, const vector<float>* scale) {
        const auto& w = f[name + part].data;
        chip->layer(from, 1, to, to, mode, [&](int o, int i) { return w[size_t(o) * from.width + i] * (scale ? (*scale)[o] : 1); }, [](int) { return 0.f; });
      };
      chip->norm(steps, even, layers[l].norm1, layers[l].shift1);
      product(".in", even, three, G::PLAIN, nullptr);
      chip->attend(three, even);
      product(".out", even, steps, G::ADD, &layers[l].scale1);
      chip->norm(steps, even, layers[l].norm2, layers[l].shift2);
      product(".linear1", even, wide, G::GELU, nullptr);
      product(".linear2", wide, steps, G::ADD, &layers[l].scale2);
    }
    G::Rows x = chip->rows(G::STEPS, MIMI);
    add("sea.0", chip->source(), x, x, G::ELU, false);
    for (int i = 0; i < 3; i++) {
      const string wide = "sea." + std::to_string(2 + 3 * i), rest = "sea." + std::to_string(3 + 3 * i);
      const int rows = x.rows * RATIO[i], width = f[wide].size[1];
      const G::Rows next = chip->rows(rows, width), plain = chip->rows(rows, width), half = chip->rows(rows, width / 2), sum = chip->rows(rows, width);
      add(wide, x, next, plain, G::ELU_AND_PLAIN, true);
      add(rest + ".a", next, half, half, G::ELU, false);
      add(rest + ".b", half, sum, plain, G::ADD_THEN_ELU, false);
      x = sum;
    }
    const G::Rows sound = chip->sound();
    add("sea.11", x, sound, sound, G::SOUND, false);
    chip->finish();
    graphics = std::move(chip);
  }

  static constexpr int BEFORE = 8; // rows of silence before the first step
  static constexpr int WARM = 3;   // steps that fill what the layers look back at

  struct Piece {
    string key;
    vector<float> frames, samples;
    int count() const { return frames.size() / LATENT; }
    int steps() const { return count() * STEPS; }
    Memory<float> x, keys, values, queries;
  };

  /** The last layers go through the sound in short stretches, and keep the rows the next stretch looks back at. */
  struct Stretch {
    const Sound& s;
    struct Level { Memory<float> look, half, wide; vector<float> carry; } level[3];
    Memory<float> tail;
    static constexpr int ROOM = 1024;
    explicit Stretch(const Sound& s) : s(s), tail((ROOM * 4 + 2) * 64) {
      const int rows[3] = {ROOM, ROOM * 5, ROOM * 4};
      for (int i = 0; i < 3; i++) {
        const int width = s.resA[i].in;
        level[i].look.alloc(size_t(rows[i] + 2) * width), level[i].half.alloc(size_t(rows[i]) * width / 2), level[i].wide.alloc(size_t(rows[i] + 16) * width);
        level[i].carry.resize(size_t(RATIO[i]) * width);
      }
    }
    void reset() {
      for (auto& l : level) std::fill(l.carry.begin(), l.carry.end(), 0.f);
      for (int i = 0; i < 3; i++) memset(level[i].look.data, 0, 2 * s.resA[i].in * 4);
      memset(tail.data, 0, 2 * 64 * 4);
    }
    /** x += b(elu(a(elu(x)))) */
    void residual(int i, float* x, int rows) {
      const Conv &a = s.resA[i], &b = s.resB[i];
      const int width = a.in;
      float *look = level[i].look.data, *half = level[i].half.data;
      memcpy(look + 2 * width, x, size_t(rows) * width * 4);
      elu(look + 2 * width, rows * width);
      for (int r = 0; r < rows; r++) memcpy(half + size_t(r) * a.out, a.bias.data(), a.out * 4);
      multiply(look, width, rows, a.w.w.data, a.w.k, a.w.panels, half, a.out);
      memmove(look, look + size_t(rows) * width, 2 * width * 4);
      elu(half, rows * a.out);
      for (int r = 0; r < rows; r++) for (int d = 0; d < width; d++) x[size_t(r) * width + d] += b.bias[d];
      multiply(half, a.out, rows, b.w.w.data, b.w.k, b.w.panels, x, width);
    }
    /** Makes `rows` rows into RATIO[i] times as many. `x` is changed. */
    float* widen(int i, float* x, int rows) {
      const Conv& c = s.wider[i];
      const int made = rows * RATIO[i], carry = RATIO[i] * c.out;
      float* y = level[i].wide.data;
      elu(x, rows * c.in);
      memcpy(y, level[i].carry.data(), size_t(carry) * 4);
      memset(y + carry, 0, size_t(made) * c.out * 4);
      multiply(x, c.in, rows, c.w.w.data, c.in, c.w.panels, y, carry);
      memcpy(level[i].carry.data(), y + size_t(made) * c.out, size_t(carry) * 4);
      for (int r = 0; r < made; r++) for (int d = 0; d < c.out; d++) y[size_t(r) * c.out + d] += c.bias[d];
      return y;
    }
    void finish(float* x, int rows, float* samples) {
      elu(x, rows * 64);
      memcpy(tail + 2 * 64, x, size_t(rows) * 64 * 4);
      alignas(32) float out[16];
      for (int r = 0; r < rows; r++) {
        memset(out, 0, 64);
        kernel<1>(tail + r * 64, 0, s.end.w.k, s.end.w.w.data, out, 0);
        samples[r] = out[0] + s.end.bias[0];
      }
      memmove(tail.data, tail + size_t(rows) * 64, 2 * 64 * 4);
    }
  };

  void slice(Piece& piece, int from, int to) const {
    thread_local Stretch stretch(*this);
    thread_local Memory<float> a(size_t(200) * MIMI);
    stretch.reset();
    const int begin = max(0, from - WARM), rows = to - begin;
    for (int r = 0; r < rows; r++) memcpy(a + r * MIMI, start.bias.data(), MIMI * 4);
    multiply(piece.x + (BEFORE + begin - 6) * MIMI, MIMI, rows, start.w.w.data, start.w.k, start.w.panels, a.data, MIMI);
    float* x = stretch.widen(0, a.data, rows);
    const int width = resA[0].in;
    float sound[1920];
    for (int step = 0; step < rows; step += 8) {
      const int count = min(8, rows - step) * 6;
      float* part = x + size_t(step) * 6 * width;
      stretch.residual(0, part, count);
      float* second = stretch.widen(1, part, count);
      for (int at = 0; at < count * 5; at += 120) {
        const int some = min(120, count * 5 - at);
        float* here = second + size_t(at) * resA[1].in;
        stretch.residual(1, here, some);
        float* third = stretch.widen(2, here, some);
        stretch.residual(2, third, some * 4);
        stretch.finish(third, some * 4, sound);
        const int first = (begin + step) * 120 + at * 4;
        for (int i = 0; i < some * 4; i++) if (first + i >= from * 120) piece.samples[first + i] = sound[i];
      }
    }
  }

  /** The steps from..to of the frames: 16 for each frame. */
  void open(Piece& p, int from, int to) const {
    float in[LATENT], wide[2][MIMI] = {};
    auto widen = [&](int frame, float* out) {
      memset(out, 0, MIMI * 4);
      if (frame < 0) return;
      for (int d = 0; d < LATENT; d++) in[d] = p.frames[size_t(frame) * LATENT + d] * std[d] + mean[d];
      multiply(in, LATENT, 1, first.w.data, LATENT, first.panels, out, MIMI);
    };
    widen(from / STEPS - 1, wide[1]);
    for (int s = from; s < to; s++) {
      const int j = s % STEPS;
      if (!j) memcpy(wide[0], wide[1], sizeof wide[0]), widen(s / STEPS, wide[1]);
      float* out = p.x + size_t(BEFORE + s) * MIMI;
      for (int d = 0; d < MIMI; d++) out[d] = wide[1][d] * up[d * 32 + j] + wide[0][d] * up[d * 32 + 16 + j];
    }
  }
  /** The first half: from frames to the input of the convolutions. */
  void prepare(vector<Piece>& pieces) const {
    constexpr int CHUNK = 64;
    struct Part { Piece* piece; int from, to; };
    vector<Part> chunks;
    for (Piece& p : pieces) {
      const size_t steps = p.steps(), padded = (steps + 15) / 16 * 16;
      p.x.alloc((steps + BEFORE) * MIMI), p.keys.alloc(padded * MIMI), p.values.alloc(steps * MIMI), p.queries.alloc(steps * MIMI);
      memset(p.x.data, 0, size_t(BEFORE) * MIMI * 4);
      for (int at = 0; at < p.steps(); at += CHUNK) chunks.push_back({&p, at, min(p.steps(), at + CHUNK)});
    }
    pool->run(chunks.size(), [&](int t) { open(*chunks[t].piece, chunks[t].from, chunks[t].to); });
    struct Room { Memory<float> n{CHUNK * MIMI}, wide{CHUNK * MIMI_INNER}, y{CHUNK * MIMI}; Memory<int8_t> small{CHUNK * MIMI_INNER}; float scales[CHUNK]; };
    auto apply = [](Room& room, const float* x, int m, const Bytes& w, float* y) {
      for (int r = 0; r < m; r++) room.scales[r] = quantize(x + size_t(r) * w.k, room.small + size_t(r) * w.k, w.k);
      multiply(room.small.data, room.scales, m, w, 0, w.panels, y);
    };
    for (const Layer& layer : layers) {
      pool->run(chunks.size(), [&](int t) {
        thread_local Room room;
        auto [p, from, to] = chunks[t];
        const size_t padded = (p->steps() + 15) / 16 * 16, steps = p->steps();
        for (int s = from; s < to; s++) normalize(p->x + size_t(BEFORE + s) * MIMI, room.n + (s - from) * MIMI, MIMI, layer.norm1.data(), layer.shift1.data(), 1e-5f);
        apply(room, room.n.data, to - from, layer.in, room.wide.data);
        for (int s = from; s < to; s++) for (int h = 0; h < MIMI_HEADS; h++) {
          float *q = room.wide + (s - from) * MIMI * 3 + h * HEAD, *k = q + MIMI, *v = k + MIMI;
          turns.turn(q, s), turns.turn(k, s);
          memcpy(p->queries + size_t(s) * MIMI + h * HEAD, q, HEAD * 4);
          putKey(p->keys + h * padded * HEAD, s, k);
          memcpy(p->values + (h * steps + s) * HEAD, v, HEAD * 4);
        }
      });
      pool->run(chunks.size(), [&](int t) {
        thread_local Room room;
        auto [p, from, to] = chunks[t];
        const size_t padded = (p->steps() + 15) / 16 * 16, steps = p->steps();
        alignas(32) float scores[CONTEXT + 64];
        memset(room.n.data, 0, size_t(to - from) * MIMI * 4);
        for (int h = 0; h < MIMI_HEADS; h++) for (int s = from; s < to; s++) {
          const int oldest = max(0, s - CONTEXT + 1), panel = oldest / 16;
          meet(p->queries + size_t(s) * MIMI + h * HEAD, p->keys + (h * padded + panel * 16) * HEAD, s / 16 - panel + 1, scores);
          float* mine = scores + (oldest - panel * 16);
          shares(mine, s - oldest + 1);
          collect(mine, p->values + (h * steps + oldest) * HEAD, s - oldest + 1, room.n + (s - from) * MIMI + h * HEAD);
        }
        const int m = to - from;
        float* x = p->x + size_t(BEFORE + from) * MIMI;
        apply(room, room.n.data, m, layer.out, room.y.data);
        for (int r = 0; r < m; r++) {
          for (int d = 0; d < MIMI; d++) x[r * MIMI + d] += layer.scale1[d] * room.y[r * MIMI + d];
          normalize(x + r * MIMI, room.n + r * MIMI, MIMI, layer.norm2.data(), layer.shift2.data(), 1e-5f);
        }
        apply(room, room.n.data, m, layer.up, room.wide.data);
        gelu(room.wide.data, m * MIMI_INNER);
        apply(room, room.wide.data, m, layer.down, room.y.data);
        for (int r = 0; r < m; r++) for (int d = 0; d < MIMI; d++) x[r * MIMI + d] += layer.scale2[d] * room.y[r * MIMI + d];
      });
    }
  }
  /** From frames to samples. With a graphics chip, any number of sentences that have at most Graphics::ROOM steps together. */
  void make(vector<Piece>& pieces) const {
    for (Piece& p : pieces) p.samples.resize(size_t(p.steps()) * 120);
    if (graphics) draw(pieces);
    else {
      prepare(pieces);
      struct Part { Piece* piece; int from, to; };
      vector<Part> slices;
      for (Piece& p : pieces) for (int at = 0; at < p.steps(); at += 128) slices.push_back({&p, at, min(p.steps(), at + 128)});
      pool->run(slices.size(), [&](int t) { slice(*slices[t].piece, slices[t].from, slices[t].to); });
    }
    for (Piece& p : pieces) for (int i = 0; i < min(120, p.steps() * 120); i++) p.samples[i] *= i / 119.f; // a new decoder starts with a click
  }
  void draw(vector<Piece>& pieces) const {
    struct Part { Piece* piece; int from, to; };
    vector<Part> parts;
    vector<Graphics::Tile> tiles;
    int start = 0;
    for (Piece& p : pieces) {
      p.x.alloc(size_t(p.steps() + BEFORE) * MIMI);
      open(p, 0, p.steps());
      for (int s = 0; s < p.steps(); s += 8) graphics->put(start + s, start, p.x + size_t(BEFORE + s) * MIMI);
      for (int at = 0; at < p.steps();) { // a tile starts with the last steps of the one before; the first needs none
        const int from = at ? at - WARM : 0, to = min(p.steps(), from + Graphics::STEPS);
        parts.push_back({&p, at, to}), tiles.push_back({start + from, to - from, min(from, Graphics::BEFORE), 0});
        at = to;
      }
      start += p.steps();
    }
    graphics->look(start);
    for (size_t first = 0; first < parts.size(); first += Graphics::TILES) {
      const size_t last = min(parts.size(), first + Graphics::TILES);
      graphics->run(&tiles[first], last - first);
      for (size_t t = first; t < last; t++) {
        const auto [p, from, to] = parts[t];
        graphics->get(t - first, from ? WARM * 120 : 0, (to - from) * 120, &p->samples[size_t(from) * 120]);
      }
    }
  }
};

// ---------------------------------------------------------------- the work

struct Job {
  string key;
  int urgency, tail;
  vector<int> tokens;
  int level() const { return urgency == 0 ? 0 : urgency < 10 ? 1 : 2; }
};

int main(int argc, char** argv) try {
  if (argc < 2) throw std::runtime_error("engine <weights> [threads]");
  pool = new Pool(argc > 2 && atoi(argv[2]) ? atoi(argv[2]) : max(1u, std::thread::hardware_concurrency() / 2));
  auto file = std::make_unique<File>(argv[1]);
  Speech speech(*file);
  Sound sound(*file);
  try { if (!getenv("NO_GRAPHICS")) sound.useGraphics(*file); } catch (const std::exception& error) { fprintf(stderr, "%s: the processor does it all\n", error.what()); }
  file.reset();

  if (argc > 3 && string(argv[3]) == "check") { // engine <weights> <threads> check <tokens> <frames.f32> <states.f32> <sound.f32>, for tools/check_engine.py
    vector<int> tokens;
    std::istringstream list(argv[4]);
    for (string t; std::getline(list, t, ',');) tokens.push_back(stoi(t));
    std::ifstream in(argv[5], std::ios::binary);
    vector<char> raw((std::istreambuf_iterator<char>(in)), {});
    const float* frames = reinterpret_cast<float*>(raw.data());
    const int count = raw.size() / 4 / LATENT, T = tokens.size();
    std::ofstream states(argv[6], std::ios::binary), wave(argv[7], std::ios::binary);
    vector<Speech::Item> items;
    for (int i = 0; i < T; i++) items.push_back({3, i}), memcpy(speech.x + size_t(i) * WIDTH, &speech.text.data[size_t(tokens[i]) * WIDTH], WIDTH * 4);
    speech.step(items);
    for (int i = 0; i < count; i++) {
      memset(speech.x.data, 0, WIDTH * 4);
      multiply(i ? frames + (i - 1) * LATENT : speech.bos.data(), LATENT, 1, speech.input.w.data, LATENT, speech.input.panels, speech.x.data, WIDTH);
      speech.step({{3, T + i}});
      states.write(reinterpret_cast<char*>(speech.x.data), WIDTH * 4);
      vector<float> none(LATENT);
      speech.flow(speech.x.data, none.data(), 1);
      states.write(reinterpret_cast<char*>(none.data()), LATENT * 4);
    }
    vector<Sound::Piece> pieces(1);
    pieces[0].frames.assign(frames, frames + count * LATENT);
    sound.make(pieces);
    wave.write(reinterpret_cast<char*>(pieces[0].samples.data()), pieces[0].samples.size() * 4);
    return 0;
  }

  std::mutex lock;
  std::condition_variable news;
  std::deque<Job> waiting;
  bool over = false;
  struct Row { Job job; bool used = false; int position = 0, frame = 0, end = 0, limit = 0; vector<float> frames; float last[LATENT]; };
  vector<Row> rows(ROWS);
  std::deque<Sound::Piece> prepared; // to become sound
  std::condition_variable more;
  std::thread([&] {
    for (string line; std::getline(std::cin, line);) {
      std::istringstream words(line);
      Job job;
      string list;
      if (!(words >> job.key >> job.urgency)) continue;
      words >> job.tail >> list;
      std::istringstream tokens(list);
      for (string t; std::getline(tokens, t, ',');) job.tokens.push_back(stoi(t));
      std::lock_guard hold(lock);
      if (list.empty()) { // it is in one of these places, or done
        auto same = [&](const auto& other) { return other.key == job.key; };
        if (auto it = std::find_if(waiting.begin(), waiting.end(), same); it != waiting.end()) {
          it->urgency = job.urgency;
          job = std::move(*it);
          waiting.erase(it);
        } else {
          for (Row& row : rows) if (row.used && row.job.key == job.key) row.job.urgency = job.urgency;
          if (auto it = std::find_if(prepared.begin(), prepared.end(), same); it != prepared.end()) std::rotate(prepared.begin(), it, it + 1);
          continue;
        }
      }
      waiting.insert(std::find_if(waiting.begin(), waiting.end(), [&](const Job& j) { return j.urgency > job.urgency; }), std::move(job));
      news.notify_one();
    }
    std::lock_guard hold(lock);
    over = true;
    news.notify_one();
  }).detach();

  std::mutex output;
  auto answer = [&](const string& key, const vector<float>& samples) {
    std::lock_guard hold(output);
    printf("%s %zu\n", key.c_str(), samples.size());
    fwrite(samples.data(), 4, samples.size(), stdout);
    fflush(stdout);
  };
  // With a graphics chip, sound is made while the next frames are.
  auto finish = [&](vector<Sound::Piece>& pieces) {
    sound.make(pieces);
    for (const auto& p : pieces) answer(p.key, p.samples);
  };
  bool last = false;
  std::thread sounds;
  if (sound.graphics) sounds = std::thread([&] {
    for (;;) {
      vector<Sound::Piece> pieces;
      {
        std::unique_lock hold(lock);
        more.wait(hold, [&] { return last || !prepared.empty(); });
        if (prepared.empty()) return;
        // About a tenth of a second of work, so something urgent is soon next.
        for (int steps = 0; !prepared.empty() && (pieces.empty() || steps + prepared.front().steps() <= Graphics::ROOM / 4); prepared.pop_front()) {
          steps += prepared.front().steps();
          pieces.push_back(std::move(prepared.front()));
        }
      }
      finish(pieces);
    }
  });
  fprintf(stderr, "ready\n");

  std::mt19937 random{std::random_device{}()};
  std::normal_distribution<float> normal(0, std::sqrt(TEMPERATURE));
  constexpr int KEPT = 8; // rows only for listeners
  for (;;) {
    int prefill = 0, level;
    vector<Speech::Item> items;
    vector<int> active;
    vector<string> refused;
    auto place = [&](const Speech::Item& item) { items.push_back(item); return speech.x + (items.size() - 1) * WIDTH; };
    {
      std::unique_lock hold(lock);
      if (std::none_of(rows.begin(), rows.end(), [](const Row& r) { return r.used; })) {
        news.wait(hold, [&] { return over || !waiting.empty(); });
        if (waiting.empty()) break;
      }
      // The most urgent that is here or waits. The rest stands still while there is something for a listener.
      level = waiting.empty() ? 2 : waiting.front().level();
      for (const Row& row : rows) if (row.used) level = min(level, row.job.level());
      for (int r = 0; r < ROWS - (level == 2 ? KEPT : 0) && !waiting.empty() && waiting.front().level() == level; r++) {
        if (rows[r].used) continue;
        const auto& tokens = waiting.front().tokens;
        const int count = tokens.size();
        if (!count || count > LONGEST || std::any_of(tokens.begin(), tokens.end(), [&](int t) { return t < 0 || t >= speech.text.size[0]; })) {
          refused.push_back(waiting.front().key);
          waiting.pop_front();
          continue;
        }
        if (prefill && prefill + count > PREFILL) break;
        Row& row = rows[r];
        row.job = std::move(waiting.front());
        waiting.pop_front();
        row.used = true, row.frame = 0, row.end = 1 << 30, row.frames.clear();
        for (int i = 0; i < count; i++) memcpy(place({r, i}), &speech.text.data[size_t(row.job.tokens[i]) * WIDTH], WIDTH * 4);
        prefill += count, row.position = count;
        row.limit = min(int(std::ceil((count / 3.0 + 2) * 12.5)), OWN - count);
        memcpy(row.last, speech.bos.data(), LATENT * 4);
      }
      for (int r = 0; r < ROWS; r++) if (rows[r].used && rows[r].job.level() == level) active.push_back(r);
    }
    for (const string& key : refused) answer(key, {});
    if (active.empty()) continue;
    for (int r : active) {
      float* x = place({r, rows[r].position++});
      memset(x, 0, WIDTH * 4);
      multiply(rows[r].last, LATENT, 1, speech.input.w.data, LATENT, speech.input.panels, x, WIDTH);
    }
    speech.step(items);

    static Memory<float> states(ROWS * WIDTH), frames(ROWS * LATENT);
    vector<int> going, done;
    for (size_t i = 0; i < active.size(); i++) {
      Row& row = rows[active[i]];
      const float* state = speech.x + (prefill + i) * WIDTH;
      float eos = speech.eosBias;
      for (int d = 0; d < WIDTH; d++) eos += state[d] * speech.eos[d];
      if (row.frame >= LEAST_FRAMES && row.end == 1 << 30 && eos > END) row.end = row.frame + row.job.tail;
      if (row.frame >= row.end || row.frame >= row.limit) { done.push_back(active[i]); continue; }
      memcpy(states + going.size() * WIDTH, state, WIDTH * 4);
      for (int d = 0; d < LATENT; d++) frames[going.size() * LATENT + d] = normal(random);
      going.push_back(active[i]);
    }
    if (!going.empty()) speech.flow(states.data, frames.data, going.size());
    for (size_t i = 0; i < going.size(); i++) {
      Row& row = rows[going[i]];
      memcpy(row.last, frames + i * LATENT, LATENT * 4);
      row.frames.insert(row.frames.end(), row.last, row.last + LATENT);
      row.frame++;
    }
    if (done.empty()) continue;
    vector<Sound::Piece> pieces(done.size());
    for (size_t i = 0; i < done.size(); i++) pieces[i].key = rows[done[i]].job.key, pieces[i].frames = std::move(rows[done[i]].frames);
    if (!sound.graphics) finish(pieces);
    std::lock_guard hold(lock);
    for (size_t i = 0; i < done.size(); i++) {
      rows[done[i]].used = false;
      if (!sound.graphics) continue;
      if (rows[done[i]].job.level() < 2) prepared.push_front(std::move(pieces[i]));
      else prepared.push_back(std::move(pieces[i]));
    }
    more.notify_one();
  }
  if (sounds.joinable()) {
    { std::lock_guard hold(lock); last = true; }
    more.notify_one();
    sounds.join();
  }
} catch (const std::exception& error) {
  fprintf(stderr, "engine: %s\n", error.what());
  return 1;
}
