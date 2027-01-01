// Multiplies rows of floats by rows of 8-bit weights, with what the processor offers.
#pragma once

#include <cstdint>

namespace leaf {

// out[r * out_stride + c] = dot(x[r * n], w[c * n]) for r < rows and c < cols.
void Multiply(const float* x, int rows, const int8_t* w, int cols, int n, float* out,
              int out_stride);

}  // namespace leaf
