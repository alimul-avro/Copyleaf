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

struct Box {
  int x0, y0, x1, y1;
};

struct Line {
  std::string text;
  float sure;
  Box at;      // In pixels of the picture that came in.
  bool first;  // Starts a paragraph.
};

// Chinese and Japanese are written without spaces, but Tesseract puts them between the characters.
std::string WithoutGaps(const std::string& s) {
  const auto wide = [](const std::string& c) {
    if (c.size() != 3) return c.size() == 4 && static_cast<uint8_t>(c[1]) >= 0xa0;
    const int u = (c[0] & 15) << 12 | (c[1] & 63) << 6 | (c[2] & 63);
    return (u >= 0x3000 && u < 0x3100) || (u >= 0x3400 && u < 0xa000) || (u >= 0xf900 && u < 0xfb00) || (u >= 0xff00 && u < 0xff66);
  };
  std::vector<std::string> chars;
  for (size_t i = 0; i < s.size();) {
    const auto c = static_cast<uint8_t>(s[i]);
    const size_t n = c < 0xc0 ? 1 : c < 0xe0 ? 2 : c < 0xf0 ? 3 : 4;
    chars.push_back(s.substr(i, n));
    i += n;
  }
  std::string out;
  for (size_t i = 0; i < chars.size(); ++i) {
    if (chars[i] == " " && i > 0 && i + 1 < chars.size()) {
      const std::string &a = chars[i - 1], &b = chars[i + 1];
      const auto digit = [](const std::string& c) { return c[0] >= '0' && c[0] <= '9'; };
      if ((wide(a) && (wide(b) || digit(b))) || (wide(b) && digit(a))) continue;
    }
    out += chars[i];
  }
  return out;
}

std::vector<Line> Lines(tesseract::TessBaseAPI* api, int times) {
  std::vector<Line> lines;
  if (api->Recognize(nullptr)) return lines;
  const std::unique_ptr<tesseract::ResultIterator> it(api->GetIterator());
  if (!it) return lines;
  const auto level = tesseract::RIL_TEXTLINE;
  do {
    if (it->Empty(level)) continue;
    const std::unique_ptr<char[]> text(it->GetUTF8Text(level));
    int x0, y0, x1, y1;
    if (!text || !it->BoundingBox(level, &x0, &y0, &x1, &y1)) continue;
    std::string t = text.get();
    while (!t.empty() && (t.back() == '\n' || t.back() == ' ')) t.pop_back();
    const float sure = it->Confidence(level);
    // Icons and edges come out as a few letters that it isn't sure of.
    if (t.empty() || sure < 55) continue;
    lines.push_back({WithoutGaps(t), sure, {x0 / times, y0 / times, x1 / times, y1 / times},
                     it->IsAtBeginningOf(tesseract::RIL_PARA)});
  } while (it->Next(level));
  return lines;
}

// Finds what looks like a line of text and isn't in [lines]. [g] is evened out: dark on light.
std::vector<Box> Missed(const Gray& g, int times, const std::vector<Line>& lines) {
  const int w = g.w / times, h = g.h / times;
  std::vector<uint8_t> ink(static_cast<size_t>(w) * h);
  for (int y = 0; y < h; ++y) {
    for (int x = 0; x < w; ++x) {
      ink[static_cast<size_t>(y) * w + x] =
          g.p[static_cast<size_t>(y * times + times / 2) * g.w + x * times + times / 2] < 140;
    }
  }
  for (const Line& l : lines) {
    for (int y = std::max(0, l.at.y0 - 2); y < std::min(h, l.at.y1 + 2); ++y) {
      const int x0 = std::max(0, l.at.x0 - 3), x1 = std::min(w, l.at.x1 + 3);
      if (x1 > x0) std::fill_n(&ink[static_cast<size_t>(y) * w + x0], x1 - x0, uint8_t{0});
    }
  }
  // Pieces of ink in each row, where small gaps such as those between words don't count, joined
  // with the pieces that they touch in the row above.
  const int kGap = 12;
  struct Run {
    int x0, x1, part;
  };
  std::vector<int> parent;
  std::vector<Box> boxes;
  std::vector<int> amount;
  const auto root = [&](int i) {
    while (parent[i] != i) i = parent[i] = parent[parent[i]];
    return i;
  };
  std::vector<Run> above, here;
  for (int y = 0; y < h; ++y) {
    here.clear();
    const uint8_t* row = &ink[static_cast<size_t>(y) * w];
    for (int x = 0; x < w; ++x) {
      if (!row[x]) continue;
      if (!here.empty() && x - here.back().x1 <= kGap) {
        here.back().x1 = x + 1;
      } else {
        here.push_back({x, x + 1, -1});
      }
    }
    size_t k = 0;
    for (Run& r : here) {
      while (k > 0 && above[k - 1].x1 > r.x0) --k;
      while (k < above.size() && above[k].x1 <= r.x0) ++k;
      for (size_t i = k; i < above.size() && above[i].x0 < r.x1; ++i) {
        const int p = root(above[i].part);
        if (r.part < 0) {
          r.part = p;
        } else if (root(r.part) != p) {
          parent[p] = root(r.part);
        }
      }
      if (r.part < 0) {
        r.part = static_cast<int>(parent.size());
        parent.push_back(r.part);
        boxes.push_back({r.x0, y, r.x1, y + 1});
        amount.push_back(0);
      }
      Box& b = boxes[r.part];
      b = {std::min(b.x0, r.x0), std::min(b.y0, y), std::max(b.x1, r.x1), std::max(b.y1, y + 1)};
      for (int x = r.x0; x < r.x1; ++x) amount[r.part] += row[x];
    }
    above.swap(here);
  }
  std::vector<Box> parts;
  std::vector<int> inks;
  std::vector<int> place(parent.size(), -1);
  for (size_t i = 0; i < parent.size(); ++i) {
    const int p = root(static_cast<int>(i));
    if (place[p] < 0) {
      place[p] = static_cast<int>(parts.size());
      parts.push_back(boxes[i]);
      inks.push_back(amount[i]);
      continue;
    }
    Box& b = parts[place[p]];
    const Box& c = boxes[i];
    b = {std::min(b.x0, c.x0), std::min(b.y0, c.y0), std::max(b.x1, c.x1), std::max(b.y1, c.y1)};
    inks[place[p]] += amount[i];
  }
  std::vector<Box> found;
  for (size_t i = 0; i < parts.size(); ++i) {
    const Box& b = parts[i];
    const int bw = b.x1 - b.x0, bh = b.y1 - b.y0;
    // Not a frame, a drawn line, a full area, or a picture.
    if (bh < 6 || bh > 90 || bw < bh || inks[i] * 20 < bw * bh || inks[i] * 10 > bw * bh * 7) continue;
    Box all = b;
    // Dots and marks above and below the letters.
    for (const Box& c : parts) {
      if (c.y1 - c.y0 <= bh / 2 && c.x0 >= b.x0 - 2 && c.x1 <= b.x1 + bh && c.y1 >= b.y0 - bh / 4 && c.y0 <= b.y1 + bh / 4) {
        all = {std::min(all.x0, c.x0), std::min(all.y0, c.y0), std::max(all.x1, c.x1), std::max(all.y1, c.y1)};
      }
    }
    found.push_back({std::max(0, all.x0 - 4), std::max(0, all.y0 - 3), std::min(w, all.x1 + 4), std::min(h, all.y1 + 3)});
    // A screen full of pictures shouldn't take forever.
    if (found.size() == 80) break;
  }
  return found;
}

// Puts a line where it belongs between the others: above the first one below it in its column.
void Insert(Line l, std::vector<Line>* lines) {
  const auto column = [&](const Line& o) { return o.at.x0 < l.at.x1 && l.at.x0 < o.at.x1; };
  const int space = l.at.y1 - l.at.y0;
  size_t i = 0;
  while (i < lines->size() && !(column((*lines)[i]) && (*lines)[i].at.y0 > l.at.y0)) ++i;
  l.first = true;
  if (i > 0 && column((*lines)[i - 1]) && l.at.y0 - (*lines)[i - 1].at.y1 < space) l.first = false;
  if (i < lines->size() && (*lines)[i].at.y0 - l.at.y1 < space) (*lines)[i].first = false;
  lines->insert(lines->begin() + static_cast<ptrdiff_t>(i), std::move(l));
}

// Joins pieces that stand close together in one row, such as a heading of which Tesseract found
// only one word.
void Join(std::vector<Line>* lines) {
  for (size_t i = 0; i < lines->size(); ++i) {
    for (size_t k = 0; k < lines->size(); ++k) {
      if (i == k) continue;
      Line &a = (*lines)[i], &b = (*lines)[k];  // [b] is to the right of [a].
      const int ah = a.at.y1 - a.at.y0, bh = b.at.y1 - b.at.y0, gap = b.at.x0 - a.at.x1;
      const int both = std::min(a.at.y1, b.at.y1) - std::max(a.at.y0, b.at.y0);
      if (b.at.x0 <= a.at.x0 || gap < -4 || gap * 10 > std::max(ah, bh) * 6) continue;
      if (both * 10 < std::min(ah, bh) * 6 || std::max(ah, bh) > std::min(ah, bh) * 2) continue;
      // Hebrew and Arabic letters start with these bytes, and run from right to left.
      const bool left = std::any_of(a.text.begin(), a.text.end(), [](char c) {
        return static_cast<uint8_t>(c) >= 0xd6 && static_cast<uint8_t>(c) <= 0xdb;
      });
      a.text = WithoutGaps(left ? b.text + ' ' + a.text : a.text + ' ' + b.text);
      a.sure = std::min(a.sure, b.sure);
      a.at = {a.at.x0, std::min(a.at.y0, b.at.y0), b.at.x1, std::max(a.at.y1, b.at.y1)};
      a.first = a.first || b.first;
      // The joined line takes the place of the one that came first.
      if (k < i) std::swap(a, b);
      lines->erase(lines->begin() + static_cast<ptrdiff_t>(std::max(i, k)));
      i = static_cast<size_t>(-1);
      break;
    }
  }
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
  std::vector<Line> best;
  double best_worth = 0;
  // Evened out first, which suits screens. A photo can be clearer as it is, and a small or
  // unusual piece when it is taken as one block.
  const struct {
    bool flat;
    tesseract::PageSegMode mode;
  } tries[] = {{true, tesseract::PSM_AUTO}, {false, tesseract::PSM_AUTO}, {true, tesseract::PSM_SINGLE_BLOCK}};
  for (const auto& way : tries) {
    const Gray g = Make(pixels, width, height, stride, red, times, way.flat);
    api.SetPageSegMode(way.mode);
    api.SetImage(g.p.data(), g.w, g.h, 1, g.w);
    api.SetSourceResolution(96 * times);
    std::vector<Line> lines = Lines(&api, times);
    if (way.flat && way.mode == tesseract::PSM_AUTO) {
      // Tesseract takes some lines for something else, often in Bangla with its long strokes.
      api.SetPageSegMode(tesseract::PSM_RAW_LINE);
      for (const Box& b : Missed(g, times, lines)) {
        api.SetRectangle(b.x0 * times, b.y0 * times, (b.x1 - b.x0) * times, (b.y1 - b.y0) * times);
        for (Line& l : Lines(&api, times)) Insert(std::move(l), &lines);
      }
    }
    double worth = 0, letters = 0;
    for (const Line& l : lines) {
      worth += (l.sure - 50) * static_cast<double>(l.text.size());
      letters += static_cast<double>(l.text.size());
    }
    if (worth > best_worth) {
      best = std::move(lines);
      best_worth = worth;
    }
    if (letters > 0 && worth / letters > 33) break;
  }
  api.Clear();
  Join(&best);
  std::string out = "[";
  for (const Line& l : best) {
    if (out.size() > 1) out += ',';
    out += "{\"t\":";
    Quote(l.text, &out);
    char rest[160];
    std::snprintf(rest, sizeof rest, ",\"c\":%d,\"x\":%d,\"y\":%d,\"w\":%d,\"h\":%d%s}", static_cast<int>(l.sure),
                  l.at.x0, l.at.y0, l.at.x1 - l.at.x0, l.at.y1 - l.at.y0, l.first ? ",\"p\":true" : "");
    out += rest;
  }
  return out + "]";
}
}  // namespace leaf
