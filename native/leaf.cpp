#include "leaf.h"

#include <cstdlib>
#include <cstring>
#include <exception>
#include <string>

#include "read.h"
#include "translate.h"

namespace {

char* Copy(const std::string& s) {
  char* p = static_cast<char*>(std::malloc(s.size() + 1));
  if (p) std::memcpy(p, s.c_str(), s.size() + 1);
  return p;
}

template <class F>
void* Open(F make, char** error) {
  try {
    return make();
  } catch (const std::exception& e) {
    if (error) *error = Copy(e.what());
    return nullptr;
  }
}

}  // namespace

void leaf_free(char* text) { std::free(text); }

void* leaf_translator_open(const char* model, const char* source, const char* target, char** error) {
  return Open([&] { return new leaf::Translator(model, source, target); }, error);
}

char* leaf_translate(void* t, const char* text) {
  try {
    return Copy(static_cast<leaf::Translator*>(t)->Translate(text));
  } catch (const std::exception&) {
    return nullptr;
  }
}

void leaf_translator_close(void* t) { delete static_cast<leaf::Translator*>(t); }

void* leaf_reader_open(const char* folder, const char* languages, char** error) {
  return Open([&] { return new leaf::Reader(folder, languages); }, error);
}

char* leaf_read(void* r, const uint8_t* pixels, int32_t w, int32_t h, int32_t stride, int32_t red) {
  try {
    return Copy(static_cast<leaf::Reader*>(r)->Read(pixels, w, h, stride, red));
  } catch (const std::exception&) {
    return nullptr;
  }
}

void leaf_reader_close(void* r) { delete static_cast<leaf::Reader*>(r); }
