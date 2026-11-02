#include "LoopsmithWebP.h"
#include "webp/encode.h"
#include "webp/mux.h"
#include "webp/demux.h"
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
struct LoopsmithWebP { WebPAnimEncoder *encoder; WebPConfig config; int width, height; };
LoopsmithWebP *LoopsmithWebPCreate(int width, int height, int loop_count, int lossless, float quality) {
    LoopsmithWebP *p = calloc(1, sizeof(*p));
    if (!p) return NULL;
    WebPAnimEncoderOptions options;
    if (!WebPAnimEncoderOptionsInit(&options) || !WebPConfigInit(&p->config)) { free(p); return NULL; }
    options.anim_params.loop_count = loop_count;
    p->config.lossless = lossless;
    p->config.quality = quality;
    p->config.method = 4;
    p->width = width; p->height = height;
    p->encoder = WebPAnimEncoderNew(width, height, &options);
    if (!p->encoder || !WebPValidateConfig(&p->config)) { LoopsmithWebPDestroy(p); return NULL; }
    return p;
}
int LoopsmithWebPAdd(LoopsmithWebP *p, const uint8_t *rgba, int stride, int timestamp) {
    WebPPicture frame;
    if (!WebPPictureInit(&frame)) return 0;
    frame.use_argb = 1; frame.width = p->width; frame.height = p->height;
    int ok = WebPPictureImportRGBA(&frame, rgba, stride) && WebPAnimEncoderAdd(p->encoder, &frame, timestamp, &p->config);
    WebPPictureFree(&frame);
    return ok;
}
int LoopsmithWebPFinish(LoopsmithWebP *p, int timestamp, const char *path) {
    if (!WebPAnimEncoderAdd(p->encoder, NULL, timestamp, NULL)) return 0;
    WebPData data = {0};
    if (!WebPAnimEncoderAssemble(p->encoder, &data)) return 0;
    FILE *f = fopen(path, "wb");
    int ok = 0;
    if (f) { ok = fwrite(data.bytes, 1, data.size, f) == data.size; if (fclose(f)) ok = 0; }
    WebPDataClear(&data);
    return ok;
}
void LoopsmithWebPDestroy(LoopsmithWebP *p) { if (p) { WebPAnimEncoderDelete(p->encoder); free(p); } }
int LoopsmithWebPInspect(const uint8_t *data, size_t size, int *width, int *height, int *frames, int *loops, int *duration) {
    WebPData input = {data, size};
    WebPAnimDecoder *decoder = WebPAnimDecoderNew(&input, NULL);
    if (!decoder) return 0;
    WebPAnimInfo info = {0};
    int ok = WebPAnimDecoderGetInfo(decoder, &info);
    *width = info.canvas_width; *height = info.canvas_height; *frames = info.frame_count; *loops = info.loop_count;
    *duration = 0;
    while (ok && WebPAnimDecoderHasMoreFrames(decoder)) {
        uint8_t *rgba;
        ok = WebPAnimDecoderGetNext(decoder, &rgba, duration);
    }
    WebPAnimDecoderDelete(decoder);
    return ok;
}
int LoopsmithWebPCopyFrame(const uint8_t *data, size_t size, int frame_index, uint8_t *rgba, size_t capacity) {
    WebPData input = {data, size};
    WebPAnimDecoder *decoder = WebPAnimDecoderNew(&input, NULL);
    if (!decoder) return 0;
    WebPAnimInfo info = {0};
    int ok = WebPAnimDecoderGetInfo(decoder, &info);
    size_t needed = (size_t)info.canvas_width * info.canvas_height * 4;
    ok = ok && frame_index >= 0 && frame_index < (int)info.frame_count && capacity >= needed;
    uint8_t *frame = NULL;
    int timestamp;
    for (int i = 0; ok && i <= frame_index; ++i) ok = WebPAnimDecoderGetNext(decoder, &frame, &timestamp);
    if (ok) memcpy(rgba, frame, needed);
    WebPAnimDecoderDelete(decoder);
    return ok;
}
