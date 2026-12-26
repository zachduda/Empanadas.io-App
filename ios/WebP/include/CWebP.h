#ifndef CWEBP_H
#define CWEBP_H

#include <stddef.h>
#include <stdint.h>

/// 0 to 100.
typedef void (*cwebp_progress)(int percent, void *_Nullable context);

/// A lossy WebP of opaque RGBX pixels (quality 0 to 100), or null. Give it back to cwebp_free().
uint8_t *_Nullable cwebp_encode(const uint8_t *_Nonnull rgbx, int width, int height, int stride, float quality,
                                cwebp_progress _Nonnull progress, void *_Nullable context, size_t *_Nonnull length);
void cwebp_free(uint8_t *_Nonnull bytes);

#endif
