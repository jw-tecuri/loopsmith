#include <stdint.h>
#include <stddef.h>
typedef struct LoopsmithWebP LoopsmithWebP;
LoopsmithWebP *LoopsmithWebPCreate(int width, int height, int loop_count, int lossless, float quality, int method, int minimize_size, size_t output_byte_limit);
int LoopsmithWebPAdd(LoopsmithWebP *, const uint8_t *rgba, int stride, int timestamp);
/// On success, sets is_animated to the assembled file's animation flag.
int LoopsmithWebPFinish(LoopsmithWebP *, int timestamp, const char *path, int *is_animated);
/// Whether the encoder refused to retain or write data over the configured budget.
int LoopsmithWebPOutputLimitExceeded(const LoopsmithWebP *);
/// Why the last LoopsmithWebPAdd or LoopsmithWebPFinish call failed.
const char *LoopsmithWebPError(const LoopsmithWebP *);
void LoopsmithWebPDestroy(LoopsmithWebP *);
