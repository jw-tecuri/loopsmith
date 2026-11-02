#include <stdint.h>
#include <stddef.h>
// Decoding support for output verification in tests.
int LoopsmithWebPInspect(const uint8_t *data, size_t size, int *width, int *height, int *frames, int *loops, int *duration);
int LoopsmithWebPCopyFrame(const uint8_t *data, size_t size, int frame_index, uint8_t *rgba, size_t capacity);
