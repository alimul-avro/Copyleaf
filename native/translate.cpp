#include "translate.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <map>
#include <stdexcept>
#include <vector>

#include "kernels.h"
#include "pieces.h"

namespace leaf {
namespace {

using Floats = std::vector<float>;

// A matrix of 8-bit weights, stored so that each output has its inputs in a row.
struct Matrix {
  int in = 0, out = 0;
  float scale = 1;
  std::vector<int8_t> w;

  // x is [rows, in], and the result [rows, out], plus [bias] when there is one.
  void Times(const float* x, int rows, const Floats* bias, Floats* y) const {
    y->resize(static_cast<size_t>(rows) * out);
    Multiply(x, rows, w.data(), out, in, y->data(), out);
    for (int r = 0; r < rows; ++r) {
      float* p = y->data() + static_cast<size_t>(r) * out;
      if (bias) {
        const float* b = bias->data();
        for (int i = 0; i < out; ++i) p[i] = p[i] * scale + b[i];
      } else {
        for (int i = 0; i < out; ++i) p[i] *= scale;
      }
    }
  }
};

struct Norm {
  Floats scale, bias;
  // Adds [add] to x, and normalizes each row.
  void Apply(float* x, const Floats& add, int rows) const {
    const int n = static_cast<int>(scale.size());
    for (int r = 0; r < rows; ++r, x += n) {
      const float* a = add.data() + static_cast<size_t>(r) * n;
      float mean = 0, var = 0;
      for (int i = 0; i < n; ++i) mean += x[i] += a[i];
      mean /= static_cast<float>(n);
      for (int i = 0; i < n; ++i) var += (x[i] - mean) * (x[i] - mean);
      const float k = 1 / std::sqrt(var / static_cast<float>(n) + 1e-9f);
      for (int i = 0; i < n; ++i) x[i] = (x[i] - mean) * k * scale[i] + bias[i];
    }
  }
};

struct Dense {
  Matrix w;
  Floats b;
  void Times(const float* x, int rows, Floats* y) const { w.Times(x, rows, b.empty() ? nullptr : &b, y); }
};

struct Attention {
  Dense q, k, v, o;
  Norm norm;
};

struct Forward {
  std::vector<Dense> layers;
  Norm norm;
  void Apply(float* x, int rows, Floats* a, Floats* b) const {
    layers[0].Times(x, rows, a);
    for (size_t i = 1; i < layers.size(); ++i) {
      for (float& f : *a) f = std::max(f, 0.f);
      layers[i].Times(a->data(), rows, b);
      std::swap(*a, *b);
    }
    norm.Apply(x, *a, rows);
  }
};

struct EncoderLayer {
  Attention self;
  Forward ffn;
};

struct DecoderLayer {
  Dense gate, input;
  Norm norm;
  Attention context;
  Forward ffn;
};

// The keys and values of one attention, kept for all steps.
struct Memory {
  Floats k, v;
};

// x is [rows, dim], the memory [length, dim].
void Attend(const Attention& at, int heads, float* x, int rows, const Memory& m, int length) {
  static thread_local Floats q, sum, out, score;
  const int dim = at.q.w.in, d = at.q.w.out, h = d / heads;
  at.q.Times(x, rows, &q);
  sum.assign(static_cast<size_t>(rows) * d, 0);
  score.resize(length);
  const float scale = 1 / std::sqrt(static_cast<float>(h));
  for (int r = 0; r < rows; ++r) {
    for (int a = 0; a < heads; ++a) {
      const float* qp = &q[static_cast<size_t>(r) * d + a * h];
      float top = -1e30f;
      for (int t = 0; t < length; ++t) {
        const float* kp = &m.k[static_cast<size_t>(t) * d + a * h];
        float s = 0;
        for (int i = 0; i < h; ++i) s += qp[i] * kp[i];
        score[t] = s * scale;
        top = std::max(top, score[t]);
      }
      float total = 0;
      for (float& s : score) total += s = std::exp(s - top);
      float* op = &sum[static_cast<size_t>(r) * d + a * h];
      for (int t = 0; t < length; ++t) {
        const float s = score[t] / total;
        if (s < 1e-7f) continue;
        const float* vp = &m.v[static_cast<size_t>(t) * d + a * h];
        for (int i = 0; i < h; ++i) op[i] += s * vp[i];
      }
    }
  }
  at.o.Times(sum.data(), rows, &out);
  (void)dim;
  at.norm.Apply(x, out, rows);
}

struct Item {
  uint64_t type;
  std::vector<int> shape;
  const char* data;
  uint64_t size;
};

int Number(const std::string& yml, const std::string& name, int otherwise) {
  const size_t at = ("\n" + yml).find("\n" + name + ": ");
  return at == std::string::npos ? otherwise : std::atoi(yml.c_str() + at + name.size() + 2);
}

[[noreturn]] void Damaged() { throw std::runtime_error("damaged model"); }

bool Starts(const std::string& s, size_t at, const char* mark) { return s.compare(at, std::strlen(mark), mark) == 0; }

// Cuts a line after the marks that end a sentence.
std::vector<std::string> Sentences(const std::string& line) {
  std::vector<std::string> out;
  size_t from = 0;
  for (size_t i = 0; i < line.size();) {
    size_t n = CharLength(&line[i], line.size() - i);
    bool end = false;
    if (line[i] == '.' || line[i] == '!' || line[i] == '?') {
      size_t k = i + 1;
      while (k < line.size() && std::strchr(".!?\"')]", line[k])) ++k;
      end = k < line.size() && line[k] == ' ';
      if (end && line[i] == '.') {
        // Not after an initial or a short form such as "Dr.", or before a small letter.
        size_t word = i;
        while (word > from && line[word - 1] != ' ') --word;
        const std::string w = line.substr(word, i - word);
        static const char* const kShort[] = {"Mr", "Mrs", "Ms", "Dr", "Prof", "St", "No", "vs", "e.g", "i.e", "Inc", "Ltd", "approx", "kl", "nr", "ca", "г", "ул", "ч"};
        if (w.size() == 1 && w[0] >= 'A' && w[0] <= 'Z') end = false;
        for (const char* s : kShort) end = end && w != s;
        const char next = k + 1 < line.size() ? line[k + 1] : ' ';
        if ((next >= 'a' && next <= 'z') || (next >= '0' && next <= '9')) end = false;
      }
      n = k - i;
    } else if (n > 1) {
      for (const char* mark : {"।", "॥", "。", "！", "？", "؟", "۔", "።"}) end = end || Starts(line, i, mark);
    }
    i += n;
    if (end) {
      out.push_back(line.substr(from, i - from));
      from = i;
    }
  }
  if (from < line.size()) out.push_back(line.substr(from));
  return out;
}

struct Figure {
  size_t from, to;
  std::string digits;  // As 0 to 9.
  uint32_t zero;       // The zero of its script.
};

// Every number in the text, in the digits of any common script.
std::vector<Figure> Figures(const std::string& s) {
  static const uint32_t kZeros[] = {'0', 0x660, 0x6f0, 0x966, 0x9e6, 0xa66, 0xae6, 0xbe6, 0xc66, 0xce6, 0xd66, 0xe50, 0xff10};
  std::vector<Figure> out;
  bool open = false;
  for (size_t i = 0; i < s.size();) {
    const size_t n = CharLength(&s[i], s.size() - i);
    uint32_t c = static_cast<uint8_t>(s[i]);
    if (n == 2) c &= 31;
    if (n == 3) c &= 15;
    for (size_t k = 1; k < n && n < 4; ++k) c = c << 6 | (s[i + k] & 63);
    uint32_t zero = 0;
    for (uint32_t z : kZeros) {
      if (c >= z && c < z + 10) zero = z;
    }
    if (zero) {
      if (!open) out.push_back({i, i, "", zero});
      out.back().digits += static_cast<char>('0' + (c - zero));
      out.back().to = i + n;
    }
    open = zero != 0;
    i += n;
  }
  return out;
}

bool Inside(const std::string& few, const std::string& many) {
  size_t k = 0;
  for (char c : many) k += k < few.size() && few[k] == c;
  return k == few.size();
}

// Small models sometimes add or lose a digit, such as 2004 for 204. Puts the number back when
// it is clear which one is meant.
std::string KeepNumbers(const std::string& from, const std::string& to) {
  const std::vector<Figure> a = Figures(from), b = Figures(to);
  if (a.size() != b.size()) return to;
  std::string out;
  size_t at = 0;
  for (size_t i = 0; i < a.size(); ++i) {
    const std::string &x = a[i].digits, &y = b[i].digits;
    if (x == y || x.size() == y.size() || x.size() < 2 || !(Inside(x, y) || Inside(y, x))) continue;
    out.append(to, at, b[i].from - at);
    for (char c : x) {
      const uint32_t u = b[i].zero + static_cast<uint32_t>(c - '0');
      if (u < 0x80) {
        out += static_cast<char>(u);
      } else if (u < 0x800) {
        out += static_cast<char>(0xc0 | u >> 6);
        out += static_cast<char>(0x80 | (u & 63));
      } else {
        out += static_cast<char>(0xe0 | u >> 12);
        out += static_cast<char>(0x80 | (u >> 6 & 63));
        out += static_cast<char>(0x80 | (u & 63));
      }
    }
    at = b[i].to;
  }
  return out.append(to, at, std::string::npos);
}

}  // namespace

struct Translator::Model {
  Model(const std::string& file, const std::string& from, const std::string& to)
      : source(from), other(to.empty() ? nullptr : new Pieces(to)) {
    const std::string raw = ReadFile(file);
    const std::map<std::string, Item> items = Read(raw);
    const auto config = items.find("special:model.yml");
    if (config == items.end()) Damaged();
    const std::string yml(config->second.data, static_cast<size_t>(config->second.size));
    heads = Number(yml, "transformer-heads", 8);
    dim = Number(yml, "dim-emb", 0);
    const int depth = Number(yml, "enc-depth", 6), steps = Number(yml, "dec-depth", 2);
    const int ffn = Number(yml, "transformer-ffn-depth", 2);
    int ffn_dec = Number(yml, "transformer-decoder-ffn-depth", 0);
    if (!ffn_dec) ffn_dec = ffn;
    if (yml.find("transformer-decoder-autoreg: rnn") == std::string::npos || dim < 8 || dim % 8 || heads < 1 ||
        depth < 1 || depth > 64 || steps < 1 || steps > 64 || ffn < 1 || ffn > 8 || ffn_dec < 1 || ffn_dec > 8) {
      throw std::runtime_error("unknown kind of model");
    }

    auto get = [&](const std::string& name) -> const Item& {
      const auto it = items.find(name);
      if (it == items.end()) Damaged();
      return it->second;
    };
    auto floats = [&](const std::string& name) {
      const Item& i = get(name);
      size_t n = 1;
      for (int s : i.shape) n *= static_cast<size_t>(s);
      if (i.type != 0x404 || i.size < n * 4) Damaged();
      Floats f(n);
      std::memcpy(f.data(), i.data, n * 4);
      return f;
    };
    // A table of words is used from its output side, the other weights from their input side.
    auto matrix = [&](const std::string& name, bool turn) {
      const Item& i = get(name);
      if (i.shape.size() != 2 || i.type != 0x4101) Damaged();
      const int a = i.shape[0], b = i.shape[1];
      const size_t n = static_cast<size_t>(a) * b;
      if (i.size < n + 4 || (turn ? a : b) % 8) Damaged();
      Matrix m;
      float q;
      std::memcpy(&q, i.data + n, 4);
      m.scale = 1 / q;
      m.w.resize(n);
      // Marian writes the weights turned around already, and keeps the old shape.
      m.in = turn ? a : b;
      m.out = turn ? b : a;
      std::memcpy(m.w.data(), i.data, n);
      return m;
    };
    auto norm = [&](const std::string& name) { return Norm{floats(name + "_ln_scale"), floats(name + "_ln_bias")}; };
    auto attention = [&](const std::string& name) {
      Attention a;
      a.q = {matrix(name + "_Wq", true), floats(name + "_bq")};
      a.k = {matrix(name + "_Wk", true), floats(name + "_bk")};
      a.v = {matrix(name + "_Wv", true), floats(name + "_bv")};
      a.o = {matrix(name + "_Wo", true), floats(name + "_bo")};
      a.norm = norm(name + "_Wo");
      return a;
    };
    auto forward = [&](const std::string& name, int n) {
      Forward f;
      for (int i = 1; i <= n; ++i) {
        f.layers.push_back({matrix(name + "_W" + std::to_string(i), true), floats(name + "_b" + std::to_string(i))});
      }
      f.norm = norm(name + "_ffn");
      return f;
    };
    if (items.count("Wemb")) {
      words = matrix("Wemb", false);
    } else {
      words = matrix("encoder_Wemb", false);
      const bool tied = !items.count("decoder_ff_logit_out_W");
      out_words.reset(new Matrix(matrix("decoder_Wemb", false)));
      if (!tied) last_words.reset(new Matrix(matrix("decoder_ff_logit_out_W", true)));
    }
    bias = floats("decoder_ff_logit_out_b");
    const Matrix& last = last_words ? *last_words : out_words ? *out_words : words;
    if (words.in != dim || last.in != dim || bias.size() != static_cast<size_t>(last.out)) Damaged();
    for (int i = 1; i <= depth; ++i) {
      const std::string l = "encoder_l" + std::to_string(i);
      encoder.push_back({attention(l + "_self"), forward(l + "_ffn", ffn)});
    }
    for (int i = 1; i <= steps; ++i) {
      const std::string l = "decoder_l" + std::to_string(i);
      decoder.push_back({{matrix(l + "_rnn_Wf", true), floats(l + "_rnn_bf")},
                         {matrix(l + "_rnn_W", true), {}},
                         norm(l + "_rnn_ffn"),
                         attention(l + "_context"),
                         forward(l + "_ffn", ffn_dec)});
    }
  }

  static std::map<std::string, Item> Read(const std::string& raw) {
    size_t at = 0;
    auto take = [&](uint64_t n) {
      if (n > raw.size() - at) Damaged();
      const char* p = raw.data() + at;
      at += static_cast<size_t>(n);
      return p;
    };
    auto number = [&] {
      uint64_t v;
      std::memcpy(&v, take(8), 8);
      return v;
    };
    if (number() != 1) Damaged();
    const uint64_t count = number();
    if (count > 10000) Damaged();
    struct Head {
      uint64_t name, type, shape, data;
    };
    std::vector<Head> heads(static_cast<size_t>(count));
    for (Head& h : heads) h = {number(), number(), number(), number()};
    std::vector<std::string> names;
    for (const Head& h : heads) {
      const char* p = take(h.name);
      names.emplace_back(p, strnlen(p, static_cast<size_t>(h.name)));
    }
    std::map<std::string, Item> items;
    for (size_t i = 0; i < heads.size(); ++i) {
      if (heads[i].shape > 8) Damaged();
      Item item{heads[i].type, {}, nullptr, heads[i].data};
      for (uint64_t k = 0; k < heads[i].shape; ++k) {
        int32_t s;
        std::memcpy(&s, take(4), 4);
        if (s < 1 || s > 10000000) Damaged();
        item.shape.push_back(s);
      }
      items[names[i]] = item;
    }
    take(number());
    for (size_t i = 0; i < heads.size(); ++i) items[names[i]].data = take(heads[i].data);
    return items;
  }

  // The meaning of a word, with its place in the sentence.
  void Word(const Matrix& table, int id, int place, float* x) const {
    const float k = table.scale * std::sqrt(static_cast<float>(dim));
    if (id < 0) {
      std::fill(x, x + dim, 0.f);
    } else {
      const int8_t* p = &table.w[static_cast<size_t>(id) * dim];
      for (int i = 0; i < dim; ++i) x[i] = p[i] * k;
    }
    const int half = dim / 2;
    const float step = std::log(10000.f) / (half - 1.f);
    for (int i = 0; i < half; ++i) {
      const float v = place * std::exp(i * -step);
      x[i] += std::sin(v);
      x[half + i] += std::cos(v);
    }
  }

  std::vector<int> Run(const std::vector<int>& in, const std::atomic<bool>* stop) const {
    const int n = static_cast<int>(in.size()) + 1;
    Floats x(static_cast<size_t>(n) * dim), a, b;
    for (int i = 0; i < n; ++i) Word(words, i + 1 < n ? in[i] : 0, i, &x[static_cast<size_t>(i) * dim]);
    Memory m;
    for (const EncoderLayer& l : encoder) {
      l.self.k.Times(x.data(), n, &m.k);
      l.self.v.Times(x.data(), n, &m.v);
      Attend(l.self, heads, x.data(), n, m, n);
      l.ffn.Apply(x.data(), n, &a, &b);
    }
    std::vector<Memory> memory(decoder.size());
    std::vector<Floats> state(decoder.size(), Floats(dim, 0.f));
    for (size_t i = 0; i < decoder.size(); ++i) {
      decoder[i].context.k.Times(x.data(), n, &memory[i].k);
      decoder[i].context.v.Times(x.data(), n, &memory[i].v);
    }
    const Matrix& table = out_words ? *out_words : words;
    const Matrix& last = last_words ? *last_words : table;
    std::vector<int> out;
    Floats y(dim), logits;
    const int most = 3 * n + 10;
    for (int t = 0, id = -1; t < most && !(stop && *stop); ++t) {
      Word(table, id, t, y.data());
      for (size_t i = 0; i < decoder.size(); ++i) {
        const DecoderLayer& l = decoder[i];
        l.gate.Times(y.data(), 1, &a);
        l.input.Times(y.data(), 1, &b);
        Floats& c = state[i];
        for (int k = 0; k < dim; ++k) {
          const float f = 1 / (1 + std::exp(-a[k]));
          c[k] = f * c[k] + (1 - f) * b[k];
          a[k] = std::max(c[k], 0.f);
        }
        l.norm.Apply(y.data(), a, 1);
        Attend(l.context, heads, y.data(), 1, memory[i], n);
        l.ffn.Apply(y.data(), 1, &a, &b);
      }
      last.Times(y.data(), 1, &bias, &logits);
      logits[1] = -1e30f;  // Never the unknown word.
      id = static_cast<int>(std::max_element(logits.begin(), logits.end()) - logits.begin());
      if (id == 0) break;
      out.push_back(id);
      // A model that is lost says the same over and over.
      const size_t s = out.size();
      if (s >= 24) {
        for (size_t w = 1; w <= 6; ++w) {
          bool same = true;
          for (size_t k = s - w * 3; same && k < s; ++k) same = out[k] == out[k - w];
          if (same) {
            out.resize(s - w * 3);
            return out;
          }
        }
      }
    }
    return out;
  }

  std::string Sentence(const std::string& s, const std::atomic<bool>* stop) const {
    const std::vector<int> ids = source.Cut(s);
    const Pieces& to = other ? *other : source;
    std::string out;
    // The models know sentences of up to about this length.
    const size_t most = 120;
    for (size_t at = 0; at < ids.size() && !(stop && *stop); at += most) {
      const std::vector<int> part(ids.begin() + at, ids.begin() + std::min(ids.size(), at + most));
      std::string piece;
      for (int id : Run(part, stop)) to.Join(id, &piece);
      if (!out.empty() && !piece.empty()) out += ' ';
      out += piece;
    }
    return out;
  }

  Pieces source;
  std::unique_ptr<Pieces> other;
  int dim = 0, heads = 8;
  Matrix words;
  std::unique_ptr<Matrix> out_words, last_words;
  Floats bias;
  std::vector<EncoderLayer> encoder;
  std::vector<DecoderLayer> decoder;
};

Translator::Translator(const std::string& model, const std::string& from, const std::string& to)
    : model_(new Model(model, from, to)) {}
Translator::~Translator() = default;

std::string Translator::Translate(const std::string& text, const std::atomic<bool>* stop) const {
  std::string out;
  for (size_t from = 0; from <= text.size();) {
    size_t to = text.find('\n', from);
    if (to == std::string::npos) to = text.size();
    std::string line = text.substr(from, to - from);
    if (!line.empty() && line.back() == '\r') line.pop_back();
    std::string done;
    for (const std::string& s : Sentences(line)) {
      if (s.find_first_not_of(" \t") == std::string::npos) continue;
      const std::string one = KeepNumbers(s, model_->Sentence(s, stop));
      if (!done.empty() && !one.empty()) done += ' ';
      done += one;
    }
    if (from) out += '\n';
    out += done;
    from = to + 1;
  }
  return out;
}

}  // namespace leaf
