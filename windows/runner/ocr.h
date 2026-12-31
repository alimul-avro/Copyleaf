#ifndef RUNNER_OCR_H_
#define RUNNER_OCR_H_

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

namespace ocr {
// Reads the text in a picture with the engine built into Windows. Nothing leaves the PC.
// `done` runs on the calling thread, which must have a message loop. When `ok` is false,
// `text` is the reason.
void Recognize(std::vector<uint8_t> image,
               std::function<void(bool ok, const std::string& text)> done);
}  // namespace ocr

#endif  // RUNNER_OCR_H_
