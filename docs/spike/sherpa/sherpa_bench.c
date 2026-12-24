// In-process benchmark of sherpa-onnx Pocket TTS through its C API (the API the
// Swift bindings wrap). Loads the model once, then generates each text RUNS times
// with a progress callback and prints one JSON line per take.
//
// cc -O2 -I<sherpa>/include sherpa_bench.c -L<sherpa>/lib -lsherpa-onnx-c-api \
//    -Wl,-rpath,<sherpa>/lib -o sherpa_bench
// sherpa_bench <label> <threads> <lm_main> <lm_flow> <decoder> <model dir> <ref.wav> <text dir> <runs>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>

#include "sherpa-onnx/c-api/c-api.h"

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

typedef struct { double t0, first; long samples; } Probe;

static int32_t on_audio(const float *s, int32_t n, float p, void *arg) {
  Probe *pr = (Probe *)arg;
  if (n > 0 && pr->first < 0) pr->first = now() - pr->t0;
  pr->samples += n;
  return 1;
}

static char *slurp(const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f) { perror(path); exit(1); }
  fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
  char *b = malloc(n + 1); fread(b, 1, n, f); b[n] = 0; fclose(f);
  return b;
}

int main(int argc, char **argv) {
  if (argc != 10) { fprintf(stderr, "bad args\n"); return 2; }
  const char *label = argv[1], *dir = argv[6], *ref = argv[7], *txt = argv[8];
  int threads = atoi(argv[2]), runs = atoi(argv[9]);
  char enc[1024], tc[1024], vocab[1024], scores[1024];
  snprintf(enc, sizeof enc, "%s/encoder.onnx", dir);
  snprintf(tc, sizeof tc, "%s/text_conditioner.onnx", dir);
  snprintf(vocab, sizeof vocab, "%s/vocab.json", dir);
  snprintf(scores, sizeof scores, "%s/token_scores.json", dir);

  double t0 = now();
  SherpaOnnxOfflineTtsConfig cfg;
  memset(&cfg, 0, sizeof cfg);
  cfg.model.num_threads = threads;
  cfg.model.provider = "cpu";
  cfg.model.pocket.lm_main = argv[3];
  cfg.model.pocket.lm_flow = argv[4];
  cfg.model.pocket.decoder = argv[5];
  cfg.model.pocket.encoder = enc;
  cfg.model.pocket.text_conditioner = tc;
  cfg.model.pocket.vocab_json = vocab;
  cfg.model.pocket.token_scores_json = scores;
  cfg.model.pocket.voice_embedding_cache_capacity = 4;
  cfg.max_num_sentences = 1;
  const SherpaOnnxOfflineTts *tts = SherpaOnnxCreateOfflineTts(&cfg);
  if (!tts) { fprintf(stderr, "create failed\n"); return 1; }
  const SherpaOnnxWave *w = SherpaOnnxReadWave(ref);
  if (!w) { fprintf(stderr, "read wave failed\n"); return 1; }
  double load = now() - t0;
  printf("{\"label\":\"%s\",\"threads\":%d,\"load_s\":%.3f}\n", label, threads, load);

  const char *names[] = {"short", "paragraph", "five"};
  for (int r = 1; r <= runs; r++) {
    for (int i = 0; i < 3; i++) {
      char path[1024];
      snprintf(path, sizeof path, "%s/%s.txt", txt, names[i]);
      char *text = slurp(path);
      SherpaOnnxGenerationConfig g;
      memset(&g, 0, sizeof g);
      g.speed = 1.0f; g.silence_scale = 0.2f;
      g.reference_audio = w->samples; g.reference_audio_len = w->num_samples;
      g.reference_sample_rate = w->sample_rate;
      Probe pr = {now(), -1, 0};
      const SherpaOnnxGeneratedAudio *a = SherpaOnnxOfflineTtsGenerateWithConfig(tts, text, &g, on_audio, &pr);
      double total = now() - pr.t0;
      double audio = (double)a->n / a->sample_rate;
      struct rusage ru; getrusage(RUSAGE_SELF, &ru);
      printf("{\"label\":\"%s\",\"threads\":%d,\"run\":%d,\"text\":\"%s\",\"ttfa_s\":%.3f,\"total_s\":%.3f,"
             "\"audio_s\":%.2f,\"rtf_x\":%.2f,\"peak_rss_mb\":%ld}\n",
             label, threads, r, names[i], pr.first, total, audio, audio / total, ru.ru_maxrss / 1048576);
      fflush(stdout);
      SherpaOnnxDestroyOfflineTtsGeneratedAudio(a);
      free(text);
    }
  }
  SherpaOnnxFreeWave(w);
  SherpaOnnxDestroyOfflineTts(tts);
  return 0;
}
