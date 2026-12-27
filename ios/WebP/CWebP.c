#include "CWebP.h"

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
