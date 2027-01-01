// Reads the text in a picture with Tesseract, on this device.
#pragma once

#include <cstdint>
#include <memory>
#include <string>

namespace leaf {

class Reader {
 public:
  // Throws std::runtime_error when a language is missing.
  Reader(const std::string& folder, const std::string& languages);
  ~Reader();

  // See leaf_read.
  std::string Read(const uint8_t* pixels, int width, int height, int stride, int red);

 private:
  struct Engine;
  std::unique_ptr<Engine> engine_;
};

}  // namespace leaf
