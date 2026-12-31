#include "LoopsmithWebP.h"
#include "webp/decode.h"
#include "webp/encode.h"
#include "webp/mux.h"
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
// WebP limits the complete RIFF file to 2^32 - 2 bytes.
#define MAX_WEBP_FILE_BYTES ((size_t)UINT32_MAX - 1)
struct LoopsmithWebP {
    WebPAnimEncoder *encoder;
    WebPConfig config;
    int width, height;
    size_t output_byte_limit;
    int output_limit_exceeded;
    char error[200];
};
static void record_encoder_error(LoopsmithWebP *p) {
    const char *message = WebPAnimEncoderGetError(p->encoder);
    snprintf(p->error, sizeof(p->error), "%s", message && *message ? message : "unknown libwebp error");
}
LoopsmithWebP *LoopsmithWebPCreate(int width, int height, int loop_count, int lossless, float quality, int method, int minimize_size, size_t output_byte_limit) {
    LoopsmithWebP *p = calloc(1, sizeof(*p));
    if (!p) return NULL;
    WebPAnimEncoderOptions options;
    if (!WebPAnimEncoderOptionsInit(&options) || !WebPConfigInit(&p->config)) { free(p); return NULL; }
    options.anim_params.loop_count = loop_count;
    p->config.lossless = lossless;
    p->config.thread_level = !lossless;
    p->config.quality = quality;
    p->config.method = method;
    options.minimize_size = minimize_size;
    p->width = width; p->height = height;
    p->output_byte_limit = output_byte_limit < MAX_WEBP_FILE_BYTES ? output_byte_limit : MAX_WEBP_FILE_BYTES;
    p->encoder = WebPAnimEncoderNew(width, height, &options);
    if (!p->encoder || !WebPValidateConfig(&p->config) ||
        !WebPAnimEncoderSetOutputByteLimit(p->encoder, p->output_byte_limit)) {
        LoopsmithWebPDestroy(p);
        return NULL;
    }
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
int LoopsmithWebPFinish(LoopsmithWebP *p, int timestamp, const char *path, int *is_animated) {
    if (!WebPAnimEncoderAdd(p->encoder, NULL, timestamp, NULL)) { record_encoder_error(p); return 0; }
    WebPData data = {0};
    if (!WebPAnimEncoderAssemble(p->encoder, &data)) {
        record_encoder_error(p);
        WebPDataClear(&data);
        return 0;
    }
    if (data.size > p->output_byte_limit) {
        p->output_limit_exceeded = 1;
        snprintf(p->error, sizeof(p->error), "WebP output byte limit reached");
        WebPDataClear(&data);
        return 0;
    }
    const uint8_t *bytes = data.bytes;
    if (data.size < 12 || memcmp(bytes, "RIFF", 4) != 0 || memcmp(bytes + 8, "WEBP", 4) != 0 ||
        ((uint32_t)bytes[4] | (uint32_t)bytes[5] << 8 | (uint32_t)bytes[6] << 16 | (uint32_t)bytes[7] << 24) != data.size - 8) {
        snprintf(p->error, sizeof(p->error), "invalid WebP RIFF header or size");
        WebPDataClear(&data);
        return 0;
    }
    WebPBitstreamFeatures features;
    if (WebPGetFeatures(bytes, data.size, &features) != VP8_STATUS_OK) {
        snprintf(p->error, sizeof(p->error), "could not read assembled WebP features");
        WebPDataClear(&data);
        return 0;
    }
    // Exclusive creation refuses any pre-existing entry, including a symlink.
    FILE *f = fopen(path, "wbx");
    int ok = 0;
    if (f) { ok = fwrite(data.bytes, 1, data.size, f) == data.size; if (fclose(f)) ok = 0; }
    if (!ok) snprintf(p->error, sizeof(p->error), "writing the file failed: %s", strerror(errno));
    if (ok) *is_animated = features.has_animation;
    WebPDataClear(&data);
    return ok;
}
int LoopsmithWebPOutputLimitExceeded(const LoopsmithWebP *p) {
    return p->output_limit_exceeded || WebPAnimEncoderOutputLimitExceeded(p->encoder);
}
const char *LoopsmithWebPError(const LoopsmithWebP *p) { return p->error; }
void LoopsmithWebPDestroy(LoopsmithWebP *p) { if (p) { WebPAnimEncoderDelete(p->encoder); free(p); } }
