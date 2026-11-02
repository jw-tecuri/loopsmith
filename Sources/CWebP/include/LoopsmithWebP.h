#include <stdint.h>
#include <stddef.h>
typedef struct LoopsmithWebP LoopsmithWebP;
LoopsmithWebP *LoopsmithWebPCreate(int width, int height, int loop_count, int lossless, float quality);
int LoopsmithWebPAdd(LoopsmithWebP *, const uint8_t *rgba, int stride, int timestamp);
int LoopsmithWebPFinish(LoopsmithWebP *, int timestamp, const char *path);
void LoopsmithWebPDestroy(LoopsmithWebP *);
// Decoding support for output verification in tests; the app never calls these, and release
// linking dead-strips them along with libwebpdemux.
int LoopsmithWebPInspect(const uint8_t *data, size_t size, int *width, int *height, int *frames, int *loops, int *duration);
int LoopsmithWebPCopyFrame(const uint8_t *data, size_t size, int frame_index, uint8_t *rgba, size_t capacity);
