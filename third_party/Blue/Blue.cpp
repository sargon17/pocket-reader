#include "Blue.h"
#include <onnxruntime_cxx_api.h>
#include <cmath>
#include <random>
#include <algorithm>

namespace {
using Ort::Value;
using Shape = std::initializer_list<int64_t>;

template<typename T>
Value tensor(T *data, size_t size, Shape shape) {
    static auto cpu = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    return Value::CreateTensor<T>(cpu, data, size, shape.begin(), shape.size());
}

using Input = std::pair<const char *, const Value *>;
Value run(Ort::Session &session, std::initializer_list<Input> inputs, const char *output) {
    std::vector<const char *> names;
    std::vector<const OrtValue *> values;
    for (auto [name, value] : inputs) {
        names.push_back(name);
        values.push_back(*value);
    }
    OrtValue *result = nullptr;
    Ort::ThrowOnError(Ort::GetApi().Run(session, nullptr, names.data(), values.data(),
                                       names.size(), &output, 1, &result));
    return Value(result);
}

struct Engine {
    Ort::Env env{ORT_LOGGING_LEVEL_WARNING, "Blue"};
    static Ort::SessionOptions settings() {
        Ort::SessionOptions options;
        // Varying chunk lengths otherwise retain the largest scratch buffers in each session.
        options.DisableCpuMemArena();
        options.SetIntraOpNumThreads(2);
        options.AddConfigEntry("session.intra_op.allow_spinning", "0");
        return options;
    }
    Ort::SessionOptions options = settings();
    Ort::Session duration, encoder, estimator, vocoder;

    Engine(std::string dir)
        : duration(env, (dir + "/duration_predictor_style.onnx").c_str(), options),
          encoder(env, (dir + "/text_encoder.onnx").c_str(), options),
          estimator(env, (dir + "/vector_estimator.onnx").c_str(), options),
          vocoder(env, (dir + "/vocoder.onnx").c_str(), options) {}
};

Engine &sharedEngine(const char *dir) {
    static Engine engine(dir);
    return engine;
}
}

// After the last word the model sometimes adds one loud click, mostly in long renders. It is a short sound on its own:
// under 60 ms, at least 20 ms after the speech, with only silence behind it.
static void removeFinalClick(float *audio, size_t length) {
    constexpr size_t block = 110, gap = 8, longest = 24; // 2.5 ms blocks
    auto loud = [&](size_t i) {
        float sum = 0;
        for (size_t k = i * block; k < (i + 1) * block; ++k) sum += audio[k] * audio[k];
        return sum > .004f * .004f * block;
    };
    size_t end = length / block;
    while (end && !loud(end - 1)) --end;
    size_t start = end, quiet = 0;
    for (size_t i = end; i && quiet <= gap; --i) {
        if (loud(i - 1)) { start = i - 1; quiet = 0; } else ++quiet;
        if (end - start > longest) return;
    }
    if (start > gap && quiet > gap) std::fill(audio + (start - 1) * block, audio + length, 0.f);
}

bool blue_prepare(const char *dir) {
    try {
        sharedEngine(dir);
        return true;
    } catch (const std::exception &error) {
        fprintf(stderr, "Blue load: %s\n", error.what());
        return false;
    }
}

// Called serially. The style contains 50x256 text features, 8x16 duration features and English speed.
int32_t blue_render(const char *dir, const int64_t *ids, size_t count, const float *style,
                    float **audio, bool (*cancelled)(void *), void *context) {
    try {
        auto &engine = sharedEngine(dir);
        if (!count || count > 300 || cancelled(context)) return 0;
        int64_t n = count;
        std::vector<float> ones(n, 1);
        auto text = tensor(const_cast<int64_t *>(ids), n, {1,n});
        auto mask = tensor(ones.data(), n, {1,1,n});
        auto ttl = tensor(const_cast<float *>(style), 12800, {1,50,256});
        auto dp = tensor(const_cast<float *>(style + 12800), 128, {1,8,16});
        auto prediction = run(engine.duration, {{"text_ids",&text},{"style_dp",&dp},{"text_mask",&mask}}, "duration");
        float seconds = *prediction.GetTensorData<float>() / style[12928];
        if (!(seconds > 0 && seconds <= 40)) return 0;
        auto embedding = run(engine.encoder, {{"text_ids",&text},{"style_ttl",&ttl},{"text_mask",&mask}}, "text_emb");

        int64_t frames = (int(seconds * 44100.0) + 3071) / 3072;
        std::vector<float> noise(144 * frames), active(frames, 1);
        std::mt19937 rng(42);
        std::normal_distribution<float> normal;
        for (auto &x : noise) x = normal(rng);
        auto latent = tensor(noise.data(), noise.size(), {1,144,frames});
        auto latentMask = tensor(active.data(), frames, {1,1,frames});
        float now = 0, one = 1;
        int64_t both = 2;
        auto current = tensor(&now, 1, {1});
        auto total = tensor(&one, 1, {1});
        auto batch = tensor(&both, 1, {1});
        // Short steps first, where the path bends most: 4 of these come close to 6 even ones.
        constexpr int steps = 4;
        constexpr float bend = -.7f, guidance = 4;
        for (int step = 1; step <= steps; ++step) {
            if (cancelled(context)) return 0;
            auto velocity = run(engine.estimator, {{"noisy_latent",&latent},{"text_emb",&embedding},
                {"style_ttl",&ttl},{"latent_mask",&latentMask},{"text_mask",&mask},
                {"current_step",&current},{"total_step",&total},{"batch",&batch}}, "velocity");
            float u = float(step) / steps;
            float next = u + bend * (std::cos(float(M_PI_2) * u) - 1 + u);
            auto guided = velocity.GetTensorData<float>(), plain = guided + noise.size();
            for (size_t i = 0; i < noise.size(); ++i)
                noise[i] += (next - now) * (plain[i] + guidance * (guided[i] - plain[i]));
            now = next;
        }
        if (cancelled(context)) return 0;
        auto wav = run(engine.vocoder, {{"latent",&latent}}, "waveform");
        auto data = wav.GetTensorData<float>();
        auto length = wav.GetTensorTypeAndShapeInfo().GetElementCount();
        float peak = 0;
        for (size_t i = 0; i < length; ++i) {
            if (!std::isfinite(data[i])) return 0;
            peak = std::max(peak, std::abs(data[i]));
        }
        if (!peak || length > 41 * 44100) return 0;
        *audio = static_cast<float *>(malloc(length * sizeof(float)));
        if (!*audio) return 0;
        float gain = std::min(1.f, .95f / peak);
        for (size_t i = 0; i < length; ++i) (*audio)[i] = data[i] * gain;
        removeFinalClick(*audio, length);
        return int32_t(length);
    } catch (const std::exception &error) {
        fprintf(stderr, "Blue: %s\n", error.what());
        return 0;
    }
}
