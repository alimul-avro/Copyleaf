#include "kernels.h"

#if defined(__x86_64__) || defined(_M_X64)
#define LEAF_X64
#include <immintrin.h>
#ifdef _MSC_VER
#include <intrin.h>
#define LEAF_AVX2
#else
#define LEAF_AVX2 __attribute__((target("avx2,fma")))
#endif
#elif defined(__ARM_NEON)
#define LEAF_NEON
#include <arm_neon.h>
#endif

namespace leaf {
namespace {

#ifdef LEAF_X64

bool HasAvx2() {
#ifdef _MSC_VER
  int r[4];
  __cpuid(r, 0);
  if (r[0] < 7) return false;
  __cpuid(r, 1);
  const bool fma = r[2] & (1 << 12), saves = r[2] & (1 << 27);
  __cpuidex(r, 7, 0);
  return fma && saves && (r[1] & (1 << 5)) && (_xgetbv(0) & 6) == 6;
#else
  return __builtin_cpu_supports("avx2") && __builtin_cpu_supports("fma");
#endif
}

LEAF_AVX2 inline __m256 Load8(const int8_t* p) {
  return _mm256_cvtepi32_ps(
      _mm256_cvtepi8_epi32(_mm_loadl_epi64(reinterpret_cast<const __m128i*>(p))));
}

LEAF_AVX2 inline float Sum(__m256 v) {
  __m128 a = _mm_add_ps(_mm256_castps256_ps128(v), _mm256_extractf128_ps(v, 1));
  a = _mm_add_ps(a, _mm_movehl_ps(a, a));
  return _mm_cvtss_f32(_mm_add_ss(a, _mm_shuffle_ps(a, a, 1)));
}

LEAF_AVX2 void Avx2(const float* x, int rows, const int8_t* w, int cols, int n, float* out,
                    int stride) {
  int r = 0;
  for (; r + 4 <= rows; r += 4, x += 4 * static_cast<intptr_t>(n), out += 4 * static_cast<intptr_t>(stride)) {
    for (int c = 0; c < cols; ++c) {
      const int8_t* p = w + static_cast<intptr_t>(c) * n;
      __m256 a = _mm256_setzero_ps(), b = a, d = a, e = a;
      for (int i = 0; i < n; i += 8) {
        const __m256 v = Load8(p + i);
        a = _mm256_fmadd_ps(v, _mm256_loadu_ps(x + i), a);
        b = _mm256_fmadd_ps(v, _mm256_loadu_ps(x + n + i), b);
        d = _mm256_fmadd_ps(v, _mm256_loadu_ps(x + 2 * n + i), d);
        e = _mm256_fmadd_ps(v, _mm256_loadu_ps(x + 3 * n + i), e);
      }
      out[c] = Sum(a);
      out[stride + c] = Sum(b);
      out[2 * stride + c] = Sum(d);
      out[3 * stride + c] = Sum(e);
    }
  }
  for (; r < rows; ++r, x += n, out += stride) {
    for (int c = 0; c < cols; ++c) {
      const int8_t* p = w + static_cast<intptr_t>(c) * n;
      __m256 a = _mm256_setzero_ps(), b = a, d = a, e = a;
      int i = 0;
      for (; i + 32 <= n; i += 32) {
        a = _mm256_fmadd_ps(Load8(p + i), _mm256_loadu_ps(x + i), a);
        b = _mm256_fmadd_ps(Load8(p + i + 8), _mm256_loadu_ps(x + i + 8), b);
        d = _mm256_fmadd_ps(Load8(p + i + 16), _mm256_loadu_ps(x + i + 16), d);
        e = _mm256_fmadd_ps(Load8(p + i + 24), _mm256_loadu_ps(x + i + 24), e);
      }
      for (; i < n; i += 8) a = _mm256_fmadd_ps(Load8(p + i), _mm256_loadu_ps(x + i), a);
      out[c] = Sum(_mm256_add_ps(_mm256_add_ps(a, b), _mm256_add_ps(d, e)));
    }
  }
}

inline float Dot(const float* x, const int8_t* w, int n) {
  __m128 a = _mm_setzero_ps(), b = a;
  const __m128i zero = _mm_setzero_si128();
  for (int i = 0; i < n; i += 8) {
    const __m128i v = _mm_loadl_epi64(reinterpret_cast<const __m128i*>(w + i));
    const __m128i s = _mm_srai_epi16(_mm_unpacklo_epi8(zero, v), 8);
    a = _mm_add_ps(a, _mm_mul_ps(_mm_loadu_ps(x + i), _mm_cvtepi32_ps(_mm_srai_epi32(_mm_unpacklo_epi16(zero, s), 16))));
    b = _mm_add_ps(b, _mm_mul_ps(_mm_loadu_ps(x + i + 4), _mm_cvtepi32_ps(_mm_srai_epi32(_mm_unpackhi_epi16(zero, s), 16))));
  }
  a = _mm_add_ps(a, b);
  a = _mm_add_ps(a, _mm_movehl_ps(a, a));
  return _mm_cvtss_f32(_mm_add_ss(a, _mm_shuffle_ps(a, a, 1)));
}

#elif defined(LEAF_NEON)

inline float Dot(const float* x, const int8_t* w, int n) {
  float32x4_t a = vdupq_n_f32(0), b = a, c = a, d = a;
  int i = 0;
  for (; i + 16 <= n; i += 16) {
    const int8x16_t v = vld1q_s8(w + i);
    const int16x8_t l = vmovl_s8(vget_low_s8(v)), h = vmovl_s8(vget_high_s8(v));
    a = vmlaq_f32(a, vld1q_f32(x + i), vcvtq_f32_s32(vmovl_s16(vget_low_s16(l))));
    b = vmlaq_f32(b, vld1q_f32(x + i + 4), vcvtq_f32_s32(vmovl_s16(vget_high_s16(l))));
    c = vmlaq_f32(c, vld1q_f32(x + i + 8), vcvtq_f32_s32(vmovl_s16(vget_low_s16(h))));
    d = vmlaq_f32(d, vld1q_f32(x + i + 12), vcvtq_f32_s32(vmovl_s16(vget_high_s16(h))));
  }
  a = vaddq_f32(vaddq_f32(a, b), vaddq_f32(c, d));
  float32x2_t s = vadd_f32(vget_low_f32(a), vget_high_f32(a));
  float sum = vget_lane_f32(vpadd_f32(s, s), 0);
  for (; i < n; ++i) sum += x[i] * w[i];
  return sum;
}

#else

inline float Dot(const float* x, const int8_t* w, int n) {
  float s = 0;
  for (int i = 0; i < n; ++i) s += x[i] * w[i];
  return s;
}

#endif

}  // namespace

void Multiply(const float* x, int rows, const int8_t* w, int cols, int n, float* out, int stride) {
#ifdef LEAF_X64
  static const bool fast = HasAvx2();
  if (fast) return Avx2(x, rows, w, cols, n, out, stride);
#endif
  for (int r = 0; r < rows; ++r)
    for (int c = 0; c < cols; ++c)
      out[static_cast<intptr_t>(r) * stride + c] = Dot(x + static_cast<intptr_t>(r) * n, w + static_cast<intptr_t>(c) * n, n);
}

}  // namespace leaf
