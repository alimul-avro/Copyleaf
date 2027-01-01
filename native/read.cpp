#include "read.h"

#include <tesseract/baseapi.h>
#include <tesseract/resultiterator.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <vector>

namespace leaf {
namespace {

// A gray picture with dark text on a light ground, which Tesseract reads best.
struct Gray {
  std::vector<uint8_t> p;
  int w, h;
};

// A screen has light text on dark and dark text on light side by side. Finds the ground of each
// small part, and keeps only how far each pixel is from it.
void Flatten(std::vector<uint8_t>* g, int w, int h) {
  const std::vector<uint8_t> from = *g;
  const int kSide = 24;
  for (int ty = 0; ty < h; ty += kSide) {
    const int y1 = std::min(h, ty + kSide);
    for (int tx = 0; tx < w; tx += kSide) {
      const int x1 = std::min(w, tx + kSide);
      int count[32] = {}, sum[32] = {}, all = 0;
      // A little of the surroundings too, for parts that are full of letters.
      for (int y = std::max(0, ty - kSide / 2); y < std::min(h, y1 + kSide / 2); ++y) {
        for (int x = std::max(0, tx - kSide); x < std::min(w, x1 + kSide); ++x) {
          const int v = from[static_cast<size_t>(y) * w + x];
          ++count[v >> 3];
          sum[v >> 3] += v;
          ++all;
        }
      }
      const int a = static_cast<int>(std::max_element(count, count + 32) - count);
      const int first = sum[a] / count[a];
      count[a] = 0;
      // Two grounds meet here.
      const int b = static_cast<int>(std::max_element(count, count + 32) - count);
      const int second = count[b] * 4 > all ? sum[b] / count[b] : first;
      int most = 1;
      for (int i = 0; i < 32; ++i) {
        if (count[i] * 200 > all) most = std::max({most, std::abs(i * 8 + 4 - first)});
      }
      // Pale text becomes darker, but noise doesn't become text.
      const int gain = std::clamp(255 * 16 / most, 16, 48);
      for (int y = ty; y < y1; ++y) {
        uint8_t* p = &(*g)[static_cast<size_t>(y) * w];
        for (int x = tx; x < x1; ++x) {
          const int d = std::min(std::abs(p[x] - first), std::abs(p[x] - second));
          p[x] = static_cast<uint8_t>(255 - std::min(255, d * gain >> 4));
        }
      }
    }
  }
}

Gray Make(const uint8_t* src, int w, int h, int stride, int red, int times, bool flat) {
  std::vector<uint8_t> g(static_cast<size_t>(w) * h);
  for (int y = 0; y < h; ++y) {
    const uint8_t* s = src + static_cast<ptrdiff_t>(y) * stride;
    for (int x = 0; x < w; ++x, s += 4) {
      g[static_cast<size_t>(y) * w + x] = static_cast<uint8_t>((s[red] * 77 + s[1] * 150 + s[2 - red] * 29) >> 8);
    }
  }
  if (flat) {
    Flatten(&g, w, h);
  } else if (std::count_if(g.begin(), g.end(), [](uint8_t v) { return v < 128; }) * 2 > w * static_cast<ptrdiff_t>(h)) {
    for (uint8_t& v : g) v = static_cast<uint8_t>(255 - v);
  }
  if (times == 1) return {std::move(g), w, h};
  Gray out{std::vector<uint8_t>(static_cast<size_t>(w) * h * times * times), w * times, h * times};
  std::vector<int> row(static_cast<size_t>(w));
  for (int y = 0; y < out.h; ++y) {
    // Smooth edges: each new pixel is a mix of the four around it.
    const int fy = std::max(0, (2 * y + 1) * 128 / times - 128), y0 = fy >> 8, y1 = std::min(h - 1, y0 + 1);
    const int b = fy & 255;
    const uint8_t *r0 = &g[static_cast<size_t>(y0) * w], *r1 = &g[static_cast<size_t>(y1) * w];
    for (int x = 0; x < w; ++x) row[x] = r0[x] * (256 - b) + r1[x] * b;
    uint8_t* o = &out.p[static_cast<size_t>(y) * out.w];
    for (int x = 0; x < out.w; ++x) {
      const int fx = std::max(0, (2 * x + 1) * 128 / times - 128), x0 = fx >> 8, x1 = std::min(w - 1, x0 + 1);
      const int a = fx & 255;
      o[x] = static_cast<uint8_t>((static_cast<int64_t>(row[x0]) * (256 - a) + static_cast<int64_t>(row[x1]) * a) >> 16);
    }
  }
  return out;
}

void Quote(const std::string& s, std::string* out) {
  *out += '"';
  for (char c : s) {
    if (c == '"' || c == '\\') *out += '\\';
    if (static_cast<uint8_t>(c) >= 32) *out += c;
  }
  *out += '"';
}

}  // namespace

struct Reader::Engine {
  tesseract::TessBaseAPI api;
};

Reader::Reader(const std::string& folder, const std::string& languages) : engine_(new Engine) {
  // Opens the files itself, because Tesseract can't open every folder name on Windows.
  const tesseract::FileReader open = [](const char* name, std::vector<char>* data) {
    std::ifstream in(std::filesystem::u8path(name), std::ios::binary | std::ios::ate);
    if (!in) return false;
    data->resize(static_cast<size_t>(in.tellg()));
    in.seekg(0);
    return static_cast<bool>(in.read(data->data(), static_cast<std::streamsize>(data->size())));
  };
  if (engine_->api.Init(folder.c_str(), 0, languages.c_str(), tesseract::OEM_LSTM_ONLY, nullptr, 0,
                        nullptr, nullptr, false, open)) {
    throw std::runtime_error("missing language");
  }
  engine_->api.SetVariable("debug_file", "");
}

Reader::~Reader() = default;

std::string Reader::Read(const uint8_t* pixels, int width, int height, int stride, int red) {
  if (width < 1 || height < 1 || stride < width * 4 || static_cast<int64_t>(width) * height > 100000000) return "[]";
  // Text on a screen is small. A very large picture is already sharp, and would be slow.
  const int64_t area = static_cast<int64_t>(width) * height;
  const int times = area < 1000000 ? 3 : area < 5000000 ? 2 : 1;
  auto& api = engine_->api;
  std::string best = "[";
  double best_worth = 0;
  // Evened out first, which suits screens. A photo can be clearer as it is, and a small or
  // unusual piece when it is taken as one block.
  const struct {
    bool flat;
    tesseract::PageSegMode mode;
  } tries[] = {{true, tesseract::PSM_AUTO}, {false, tesseract::PSM_AUTO}, {true, tesseract::PSM_SINGLE_BLOCK}};
  for (const auto& way : tries) {
    const Gray g = Make(pixels, width, height, stride, red, times, way.flat);
    std::string out = "[";
    double worth = 0, letters = 0;
    api.SetPageSegMode(way.mode);
    api.SetImage(g.p.data(), g.w, g.h, 1, g.w);
    api.SetSourceResolution(96 * times);
    if (api.Recognize(nullptr)) continue;
    const std::unique_ptr<tesseract::ResultIterator> it(api.GetIterator());
    if (!it) continue;
    do {
      const auto level = tesseract::RIL_TEXTLINE;
      if (it->Empty(level)) continue;
      const std::unique_ptr<char[]> text(it->GetUTF8Text(level));
      int x0, y0, x1, y1;
      if (!text || !it->BoundingBox(level, &x0, &y0, &x1, &y1)) continue;
      std::string t = text.get();
      while (!t.empty() && (t.back() == '\n' || t.back() == ' ')) t.pop_back();
      const float sure = it->Confidence(level);
      // Icons and edges come out as a few letters that it isn't sure of.
      if (t.empty() || sure < 55) continue;
      worth += (sure - 50) * static_cast<double>(t.size());
      letters += static_cast<double>(t.size());
      if (out.size() > 1) out += ',';
      out += "{\"t\":";
      Quote(t, &out);
      char rest[160];
      std::snprintf(rest, sizeof rest, ",\"c\":%d,\"x\":%d,\"y\":%d,\"w\":%d,\"h\":%d%s}", static_cast<int>(sure),
                    x0 / times, y0 / times, (x1 - x0) / times, (y1 - y0) / times,
                    it->IsAtBeginningOf(tesseract::RIL_PARA) ? ",\"p\":true" : "");
      out += rest;
    } while (it->Next(tesseract::RIL_TEXTLINE));
    if (worth > best_worth) {
      best = out;
      best_worth = worth;
    }
    if (letters > 0 && worth / letters > 33) break;
  }
  api.Clear();
  return best + "]";
}

}  // namespace leaf
