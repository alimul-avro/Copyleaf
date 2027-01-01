#include "pieces.h"

#include <algorithm>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <limits>
#include <stdexcept>

namespace leaf {
namespace {

const char kSpace[] = "\xe2\x96\x81";

// Reads the few kinds of fields that a SentencePiece model has.
struct Proto {
  const char* p;
  const char* end;
  int field = 0, wire = 0;
  uint64_t number = 0;
  const char* data = nullptr;
  size_t size = 0;

  uint64_t Varint() {
    uint64_t v = 0;
    for (int shift = 0; shift < 64; shift += 7) {
      if (p >= end) throw std::runtime_error("damaged vocabulary");
      const uint8_t b = static_cast<uint8_t>(*p++);
      v |= static_cast<uint64_t>(b & 127) << shift;
      if (!(b & 128)) return v;
    }
    throw std::runtime_error("damaged vocabulary");
  }
  bool Next() {
    if (p >= end) return false;
    const uint64_t key = Varint();
    field = static_cast<int>(key >> 3);
    wire = key & 7;
    if (wire == 0) {
      number = Varint();
      return true;
    }
    const uint64_t n = wire == 2 ? Varint() : wire == 5 ? 4 : wire == 1 ? 8 : ~0ull;
    if (n > static_cast<uint64_t>(end - p)) throw std::runtime_error("damaged vocabulary");
    data = p;
    size = static_cast<size_t>(n);
    p += n;
    return true;
  }
};

}  // namespace

std::string ReadFile(const std::string& path) {
  std::ifstream in(std::filesystem::u8path(path), std::ios::binary | std::ios::ate);
  if (!in) throw std::runtime_error("missing file");
  std::string s(static_cast<size_t>(in.tellg()), '\0');
  in.seekg(0);
  if (!in.read(&s[0], static_cast<std::streamsize>(s.size()))) throw std::runtime_error("unreadable file");
  return s;
}

size_t CharLength(const char* s, size_t left) {
  const uint8_t c = static_cast<uint8_t>(*s);
  const size_t n = c < 0x80 ? 1 : c < 0xe0 ? 2 : c < 0xf0 ? 3 : 4;
  return std::min(n, left);
}

Pieces::Pieces(const std::string& file) {
  const std::string raw = ReadFile(file);
  Proto all{raw.data(), raw.data() + raw.size()};
  std::fill(std::begin(bytes_), std::end(bytes_), -1);
  float lowest = std::numeric_limits<float>::max();
  while (all.Next()) {
    if (all.wire != 2) continue;
    Proto part{all.data, all.data + all.size};
    if (all.field == 1) {
      Piece piece{"", 0, 1};
      while (part.Next()) {
        if (part.field == 1) piece.text.assign(part.data, part.size);
        if (part.field == 2 && part.wire == 5) std::memcpy(&piece.score, part.data, 4);
        if (part.field == 3) piece.type = static_cast<int>(part.number);
      }
      if (piece.type == 1 || piece.type == 4) {
        ids_.emplace(piece.text, static_cast<int>(pieces_.size()));
        longest_ = std::max(longest_, piece.text.size());
        lowest = std::min(lowest, piece.score);
      }
      if (piece.type == 6 && piece.text.size() == 6) {
        bytes_[std::stoi(piece.text.substr(3, 2), nullptr, 16)] = static_cast<int>(pieces_.size());
      }
      pieces_.push_back(std::move(piece));
    } else if (all.field == 3) {
      while (part.Next()) {
        if (part.field == 2 && part.size > 4) {
          uint32_t n;
          std::memcpy(&n, part.data, 4);
          if (n > part.size - 4) throw std::runtime_error("damaged vocabulary");
          trie_.resize(n / 4);
          std::memcpy(trie_.data(), part.data + 4, trie_.size() * 4);
          replace_.assign(part.data + 4 + n, part.size - 4 - n);
        }
        if (part.field == 3) prefix_ = part.number;
        if (part.field == 4) squeeze_ = part.number;
      }
    }
  }
  if (pieces_.size() < 3) throw std::runtime_error("damaged vocabulary");
  unknown_ = lowest - 10;
}

std::string Pieces::Clean(const std::string& text) const {
  std::string out = prefix_ ? kSpace : "";
  bool space = squeeze_;  // None at the start.
  auto add = [&](const char* s, size_t n) {
    for (size_t i = 0; i < n; ++i) {
      if (s[i] == ' ') {
        if (!space || !squeeze_) out += kSpace;
        space = true;
      } else {
        out += s[i];
        space = false;
      }
    }
  };
  for (size_t i = 0; i < text.size();) {
    // The longest match in a double array (the format of Darts-clone).
    size_t best = 0;
    uint32_t value = 0;
    if (!trie_.empty()) {
      size_t node = 0;
      auto offset = [](uint32_t u) { return (u >> 10) << ((u & (1u << 9)) >> 6); };
      node ^= offset(trie_[0]);
      for (size_t k = i; k < text.size(); ++k) {
        const uint8_t c = static_cast<uint8_t>(text[k]);
        node ^= c;
        if (node >= trie_.size()) break;
        const uint32_t u = trie_[node];
        if ((u & ((1u << 31) | 0xff)) != c) break;
        node ^= offset(u);
        if (node >= trie_.size()) break;
        if ((u >> 8) & 1) {
          best = k - i + 1;
          value = trie_[node] & 0x7fffffff;
        }
      }
    }
    if (best && value < replace_.size()) {
      const char* s = replace_.data() + value;
      add(s, strnlen(s, replace_.size() - value));
      i += best;
    } else {
      const size_t n = CharLength(&text[i], text.size() - i);
      add(&text[i], n);
      i += n;
    }
  }
  if (squeeze_) {
    while (out.size() >= 3 && out.compare(out.size() - 3, 3, kSpace) == 0) out.resize(out.size() - 3);
  }
  return out;
}

std::vector<int> Pieces::Cut(const std::string& text) const {
  const std::string s = Clean(text);
  struct Best {
    float score;
    size_t from;
    int id;
  };
  std::vector<Best> best(s.size() + 1, {-std::numeric_limits<float>::infinity(), 0, 1});
  best[0].score = 0;
  std::string key;
  for (size_t i = 0; i < s.size();) {
    const size_t one = CharLength(&s[i], s.size() - i);
    bool single = false;
    for (size_t n = one; n <= longest_ && i + n <= s.size();) {
      key.assign(s, i, n);
      const auto it = ids_.find(key);
      if (it != ids_.end()) {
        const Piece& p = pieces_[it->second];
        const float score = best[i].score + (p.type == 4 ? 0 : p.score);
        if (score > best[i + n].score) best[i + n] = {score, i, it->second};
        if (n == one) single = true;
      }
      if (i + n == s.size()) break;
      n += CharLength(&s[i + n], s.size() - i - n);
    }
    if (!single && best[i].score + unknown_ > best[i + one].score) best[i + one] = {best[i].score + unknown_, i, 1};
    i += one;
  }
  std::vector<int> out;
  for (size_t i = s.size(); i > 0; i = best[i].from) {
    if (best[i].id != 1) {
      out.push_back(best[i].id);
      continue;
    }
    bool spelled = true;
    for (size_t k = best[i].from; k < i; ++k) spelled = spelled && bytes_[static_cast<uint8_t>(s[k])] >= 0;
    if (spelled) {
      for (size_t k = i; k-- > best[i].from;) out.push_back(bytes_[static_cast<uint8_t>(s[k])]);
    } else if (out.empty() || out.back() != 1) {
      out.push_back(1);  // Unknown characters in a row count as one.
    }
  }
  std::reverse(out.begin(), out.end());
  return out;
}

void Pieces::Join(int id, std::string* out) const {
  if (id < 0 || id >= size() || pieces_[id].type == 2 || pieces_[id].type == 3) return;
  const std::string& t = pieces_[id].text;
  if (pieces_[id].type == 6) {
    *out += static_cast<char>(std::stoi(t.substr(3, 2), nullptr, 16));
    return;
  }
  for (size_t i = 0; i < t.size();) {
    if (t.compare(i, 3, kSpace) == 0) {
      if (!out->empty()) *out += ' ';
      i += 3;
    } else {
      *out += t[i++];
    }
  }
}

}  // namespace leaf
