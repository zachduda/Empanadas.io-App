#include "CWebP.h"

#include <string.h>

#include "src/webp/encode.h"

typedef struct {
  cwebp_progress progress;
  void *context;
} Listener;

static int report(int percent, const WebPPicture *picture) {
  const Listener *listener = (const Listener *)picture->user_data;
  listener->progress(percent, listener->context);
  return 1;
}

uint8_t *cwebp_encode(const uint8_t *rgbx, int width, int height, int stride, float quality,
                      cwebp_progress progress, void *context, size_t *length) {
  WebPConfig config;
  WebPPicture picture;
  WebPMemoryWriter writer;
  Listener listener = {progress, context};
  *length = 0;
  if (!WebPConfigInit(&config) || !WebPPictureInit(&picture)) return NULL;
  config.quality = quality;
  picture.width = width;
  picture.height = height;
  WebPMemoryWriterInit(&writer);
  picture.writer = WebPMemoryWrite;
  picture.custom_ptr = &writer;
  picture.progress_hook = report;
  picture.user_data = &listener;
  const int made = WebPPictureImportRGBX(&picture, rgbx, stride) && WebPEncode(&config, &picture);
  WebPPictureFree(&picture);
  if (!made) {
    WebPMemoryWriterClear(&writer);
    return NULL;
  }
  *length = writer.size;
  return writer.mem;
}

void cwebp_free(uint8_t *bytes) { WebPFree(bytes); }

static int differs(const uint8_t *a, const uint8_t *b, int x) {
  return memcmp(a + 4 * x, b + 4 * x, 3) != 0;
}

cwebp_area cwebp_changed(const uint8_t *before, const uint8_t *after, int width, int height, int stride) {
  int left = width, right = -1, top = -1, bottom = -1;
  for (int y = 0; y < height; y++) {
    const uint8_t *a = before + (size_t)y * stride, *b = after + (size_t)y * stride;
    int from = 0, to = width - 1;
    while (from < width && !differs(a, b, from)) from++;
    if (from == width) continue;
    while (!differs(a, b, to)) to--;
    if (top < 0) top = y;
    bottom = y;
    if (from < left) left = from;
    if (to > right) right = to;
  }
  cwebp_area area = {0, 0, 0, 0};
  if (top < 0) return area;
  area.x = left & ~1;
  area.y = top & ~1;
  area.width = right - area.x + 1;
  area.height = bottom - area.y + 1;
  return area;
}
