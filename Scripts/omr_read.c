#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    const uint8_t *pixels;
    uint32_t width;
    uint32_t height;
} PianoOMRImagePage;

void *piano_omr_cancel_new(void);
void piano_omr_cancel_free(void *flag);
void piano_omr_string_free(char *text);
int32_t piano_omr_read(const char *model_directory, const PianoOMRImagePage *pages,
                       size_t count, const void *cancellation, char **output);

static uint8_t *load_rgba(const char *path, uint32_t *width, uint32_t *height) {
    FILE *file = fopen(path, "rb");
    if (!file) {
        perror(path);
        return NULL;
    }
    if (fread(width, 4, 1, file) != 1 || fread(height, 4, 1, file) != 1) {
        fprintf(stderr, "bad header %s\n", path);
        fclose(file);
        return NULL;
    }
    size_t count = (size_t)(*width) * (size_t)(*height) * 4;
    uint8_t *pixels = malloc(count);
    if (!pixels || fread(pixels, 1, count, file) != count) {
        fprintf(stderr, "short read %s\n", path);
        free(pixels);
        fclose(file);
        return NULL;
    }
    fclose(file);
    return pixels;
}

int main(int argc, char **argv) {
    if (argc < 3 || argc > 8) {
        fprintf(stderr, "usage: omr_read MODEL_DIR RGBA [RGBA...]\n");
        return 2;
    }
    PianoOMRImagePage pages[6];
    uint8_t *buffers[6] = {0};
    int count = argc - 2;
    for (int index = 0; index < count; index++) {
        uint32_t width = 0, height = 0;
        buffers[index] = load_rgba(argv[index + 2], &width, &height);
        if (!buffers[index]) return 1;
        pages[index].pixels = buffers[index];
        pages[index].width = width;
        pages[index].height = height;
    }
    void *cancel = piano_omr_cancel_new();
    char *output = NULL;
    int32_t status = piano_omr_read(argv[1], pages, (size_t)count, cancel, &output);
    int code = 0;
    if (status != 0 || !output) {
        fprintf(stderr, "recognize failed: %s\n", output ? output : "no message");
        code = 1;
    } else if (fputs(output, stdout) == EOF) {
        perror("stdout");
        code = 1;
    }
    if (output) piano_omr_string_free(output);
    piano_omr_cancel_free(cancel);
    for (int index = 0; index < count; index++) free(buffers[index]);
    return code;
}
