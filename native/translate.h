// Translates text with the free models of Mozilla's translations project, on this device.
// The models are small transformers with an SSRU decoder, in Marian's binary format.
#pragma once

#include <atomic>
#include <memory>
#include <string>

namespace leaf {

class Translator {
 public:
  // [target_vocab] may be empty when both languages share one. Throws std::runtime_error.
  Translator(const std::string& model, const std::string& source_vocab,
             const std::string& target_vocab);
  ~Translator();

  // Keeps line breaks. Stops early, with what it has, when [stop] becomes true.
  std::string Translate(const std::string& text, const std::atomic<bool>* stop = nullptr) const;

 private:
  struct Model;
  std::unique_ptr<Model> model_;
};

}  // namespace leaf
