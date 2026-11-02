// Animated WebP decoding used only by the tests to verify exported files; not linked into the app.
#include "LoopsmithWebPTestSupport.h"
#include "../../Sources/CWebP/webp/demux.h"
#include <string.h>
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
