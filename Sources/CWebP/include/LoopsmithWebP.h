#include <stdint.h>
#include <stddef.h>
typedef struct LoopsmithWebP LoopsmithWebP;
LoopsmithWebP *LoopsmithWebPCreate(int width, int height, int loop_count, int lossless, float quality);
int LoopsmithWebPAdd(LoopsmithWebP *, const uint8_t *rgba, int stride, int timestamp);
int LoopsmithWebPFinish(LoopsmithWebP *, int timestamp, const char *path);
void LoopsmithWebPDestroy(LoopsmithWebP *);
