#include <stddef.h>
#include <stdint.h>

#define PIANO_OMR_OPTIONAL __attribute__((weak_import))

typedef struct {
    const uint8_t *pixels;
    uint32_t width;
    uint32_t height;
} PianoOMRImagePage;

void *piano_omr_cancel_new(void) PIANO_OMR_OPTIONAL;
void piano_omr_cancel_request(const void *flag) PIANO_OMR_OPTIONAL;
void piano_omr_cancel_free(void *flag) PIANO_OMR_OPTIONAL;
void piano_omr_string_free(char *text) PIANO_OMR_OPTIONAL;
int32_t piano_omr_read(const char *model_directory, const PianoOMRImagePage *pages,
                       size_t count, const void *cancellation, char **output) PIANO_OMR_OPTIONAL;

static inline int piano_omr_available(void) {
    return piano_omr_read != NULL;
}
