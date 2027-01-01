// Cuts text into the pieces a translation model knows, in the format of SentencePiece.
#pragma once

#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

namespace leaf {

class Pieces {
 public:
  explicit Pieces(const std::string& file);

  std::vector<int> Cut(const std::string& text) const;
  // Appends one piece. A space starts a word. May leave half a character until the next piece.
  void Join(int id, std::string* out) const;
  int size() const { return static_cast<int>(pieces_.size()); }

 private:
  struct Piece {
    std::string text;
    float score;
    int type;
  };
  std::string Clean(const std::string& text) const;

  std::vector<Piece> pieces_;
  std::unordered_map<std::string, int> ids_;
  std::vector<uint32_t> trie_;  // What to replace, such as full-width letters.
  std::string replace_;
  int bytes_[256];  // The piece of each byte, for characters that have none.
  size_t longest_ = 0;
  float unknown_ = 0;
  bool prefix_ = true, squeeze_ = true;
};

// The length of the character at [s], at most [left] bytes.
size_t CharLength(const char* s, size_t left);

std::string ReadFile(const std::string& path);

}  // namespace leaf
