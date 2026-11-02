#include "LoopsmithWebP.h"
#include "webp/encode.h"
#include "webp/mux.h"
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
struct LoopsmithWebP { WebPAnimEncoder *encoder; WebPConfig config; int width, height; char error[200]; };
static void record_encoder_error(LoopsmithWebP *p) {
    const char *message = WebPAnimEncoderGetError(p->encoder);
    snprintf(p->error, sizeof(p->error), "%s", message && *message ? message : "unknown libwebp error");
}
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
    int ok = WebPPictureImportRGBA(&frame, rgba, stride);
    if (!ok) snprintf(p->error, sizeof(p->error), "importing a frame failed (libwebp error %d)", frame.error_code);
    else if (!(ok = WebPAnimEncoderAdd(p->encoder, &frame, timestamp, &p->config))) record_encoder_error(p);
    WebPPictureFree(&frame);
    return ok;
}
int LoopsmithWebPFinish(LoopsmithWebP *p, int timestamp, const char *path) {
    if (!WebPAnimEncoderAdd(p->encoder, NULL, timestamp, NULL)) { record_encoder_error(p); return 0; }
    WebPData data = {0};
    if (!WebPAnimEncoderAssemble(p->encoder, &data)) { record_encoder_error(p); return 0; }
    FILE *f = fopen(path, "wb");
    int ok = 0;
    if (f) { ok = fwrite(data.bytes, 1, data.size, f) == data.size; if (fclose(f)) ok = 0; }
    if (!ok) snprintf(p->error, sizeof(p->error), "writing the file failed: %s", strerror(errno));
    WebPDataClear(&data);
    return ok;
}
const char *LoopsmithWebPError(const LoopsmithWebP *p) { return p->error; }
void LoopsmithWebPDestroy(LoopsmithWebP *p) { if (p) { WebPAnimEncoderDelete(p->encoder); free(p); } }
