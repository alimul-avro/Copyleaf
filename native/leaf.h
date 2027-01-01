// What the app calls, in plain C. All text is UTF-8.
#pragma once

#include <stdint.h>

#ifdef _WIN32
#define LEAF_API extern "C" __declspec(dllexport)
#else
#define LEAF_API extern "C" __attribute__((visibility("default"), used))
#endif

// Frees any text that these functions return.
LEAF_API void leaf_free(char* text);

// Returns null and sets [error] when a file is missing or damaged. [target_vocab] may be empty.
LEAF_API void* leaf_translator_open(const char* model, const char* source_vocab,
                                    const char* target_vocab, char** error);
LEAF_API char* leaf_translate(void* translator, const char* text);
LEAF_API void leaf_translator_close(void* translator);

// [languages] are the names of files in [folder], such as "ben+eng".
LEAF_API void* leaf_reader_open(const char* folder, const char* languages, char** error);
// [pixels] has 4 bytes for each pixel, with the alpha last, from top to bottom. [red] is 0 for
// RGBA and 2 for BGRA. Returns JSON: [{"t":"text","c":confidence 0 to 100,"x":,"y":,"w":,"h":}],
// one entry for each line, in pixels of the picture, with "p":true at the start of a paragraph.
LEAF_API char* leaf_read(void* reader, const uint8_t* pixels, int32_t width, int32_t height,
                         int32_t stride, int32_t red);
LEAF_API void leaf_reader_close(void* reader);
