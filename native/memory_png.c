// Tesseract keeps each line of text as a PNG in memory. Without the PNG library, it would use a
// format that Leptonica can only write through temporary files, so parts of the screen would be on
// the disk for a moment. This keeps them in memory, in Leptonica's own format, and is faster.
#include "allheaders.h"

l_ok pixWriteMemPng(l_uint8** data, size_t* size, PIX* pix, l_float32 gamma) {
  l_uint32* words = NULL;
  (void)gamma;
  if (pixSerializeToMemory(pix, &words, size)) return 1;
  *data = (l_uint8*)words;
  return 0;
}

// Reading finds out the format from the data itself, so nothing calls these.
PIX* pixReadMemPng(const l_uint8* data, size_t size) { (void)data; (void)size; return NULL; }
PIX* pixReadStreamPng(FILE* f) { (void)f; return NULL; }
l_ok pixWriteStreamPng(FILE* f, PIX* pix, l_float32 gamma) { (void)f; (void)pix; (void)gamma; return 1; }
l_ok pixWritePng(const char* name, PIX* pix, l_float32 gamma) { (void)name; (void)pix; (void)gamma; return 1; }
l_ok readHeaderPng(const char* name, l_int32* w, l_int32* h, l_int32* b, l_int32* s, l_int32* c) { (void)name; (void)w; (void)h; (void)b; (void)s; (void)c; return 1; }
l_ok readHeaderMemPng(const l_uint8* data, size_t size, l_int32* w, l_int32* h, l_int32* b, l_int32* s, l_int32* c) { (void)data; (void)size; (void)w; (void)h; (void)b; (void)s; (void)c; return 1; }
l_int32 fgetPngResolution(FILE* f, l_int32* x, l_int32* y) { (void)f; (void)x; (void)y; return 1; }
l_ok isPngInterlaced(const char* name, l_int32* yes) { (void)name; (void)yes; return 1; }
l_ok fgetPngColormapInfo(FILE* f, PIXCMAP** map, l_int32* clear) { (void)f; (void)map; (void)clear; return 1; }
l_ok pixSetZlibCompression(PIX* pix, l_int32 value) { (void)pix; (void)value; return 1; }
l_ok freadHeaderPng(FILE* f, l_int32* w, l_int32* h, l_int32* b, l_int32* s, l_int32* c) { (void)f; (void)w; (void)h; (void)b; (void)s; (void)c; return 1; }
void l_pngSetReadStrip16To8(l_int32 flag) { (void)flag; }
