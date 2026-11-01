#include <stdint.h>
#include <stddef.h>
typedef struct FBWebP FBWebP;
FBWebP *FBWebPCreate(int width, int height, int playback_count, int lossless, float quality);
int FBWebPAdd(FBWebP *, const uint8_t *rgba, int stride, int timestamp);
int FBWebPFinish(FBWebP *, int timestamp, const char *path);
void FBWebPDestroy(FBWebP *);
// Decoding support for output verification.
int FBWebPInspect(const uint8_t *data, size_t size, int *width, int *height, int *frames, int *loops, int *duration);
int FBWebPCopyFrame(const uint8_t *data, size_t size, int frame_index, uint8_t *rgba, size_t capacity);
