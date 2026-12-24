#ifndef POCKET_BLUE_H
#define POCKET_BLUE_H
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
// Loads the models once. False when they do not load; the next call tries again.
bool blue_prepare(const char *dir);
size_t blue_tokens(const char *dir, const char *input, int64_t *output, size_t capacity);
int32_t blue_render(const char *dir, const int64_t *ids, size_t count, const float *style,
                    float **audio, bool (*cancelled)(void *), void *context);
#ifdef __cplusplus
}
#endif
#endif
