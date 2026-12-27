// Makes a part of a picture smaller, for the item names (see Feed.swift): every new pixel is the average of all the old
// ones it covers, each counted by how much of it is covered. Four numbers a pixel. In C, because Swift would take
// several times as long for so many pixels.
#pragma once
#include <arm_neon.h>
#include <math.h>
#include <stddef.h>
#include <stdint.h>

#define SHRINK_WIDEST 4096 // new pixels in a row

/// One old row, made narrower: for each new pixel the sum of what it covers, from `x` on in steps of `step` old pixels.
static inline void shrink_row(const uint8_t *from, float *to, int width, double x, double step) {
  int whole = (int)step;
  if (step == whole && x == (int)x) { // nothing is cut
    from += (size_t)x * 4;
    for (int i = 0; i < width; i++, to += 4) {
      uint32x4_t sum = vdupq_n_u32(0);
      for (int k = 0; k < whole; k++, from += 4)
        sum = vaddw_u16(sum, vget_low_u16(vmovl_u8(vreinterpret_u8_u32(vld1_dup_u32((const uint32_t *)from)))));
      vst1q_f32(to, vcvtq_f32_u32(sum));
    }
    return;
  }
  for (int i = 0; i < width; i++, to += 4) {
    double left = x + i * step, right = left + step - 1e-9; // not a pixel too many because of rounding
    float32x4_t sum = vdupq_n_f32(0);
    for (int p = (int)left; p < right; p++) {
      float part = (float)(fmin(right, p + 1) - fmax(left, p));
      sum = vmlaq_n_f32(sum,
                        vcvtq_f32_u32(vmovl_u16(vget_low_u16(
                            vmovl_u8(vreinterpret_u8_u32(vld1_dup_u32((const uint32_t *)(from + (size_t)p * 4))))))),
                        part);
    }
    vst1q_f32(to, sum);
  }
}

/// The part of a picture that begins at (x, y) and has width x height steps of stepX and stepY old pixels. The caller
/// makes sure that all of it is in the picture.
static inline void shrink(const uint8_t *from, size_t row, double x, double y, double stepX, double stepY, uint8_t *to,
                          size_t toRow, int width, int height) {
  if (width <= 0 || height <= 0 || width > SHRINK_WIDEST) return;
  // `line`: the old row that was made narrower last
  static _Thread_local float line[SHRINK_WIDEST * 4], sum[SHRINK_WIDEST * 4];
  int last = -1;
  float share = (float)(1 / (stepX * stepY));
  for (int j = 0; j < height; j++, to += toRow) {
    double top = y + j * stepY, bottom = top + stepY - 1e-9;
    for (int i = 0; i < width * 4; i++) sum[i] = 0;
    for (int p = (int)top; p < bottom; p++) {
      if (p != last) {
        shrink_row(from + (size_t)p * row, line, width, x, stepX);
        last = p;
      }
      float part = (float)(fmin(bottom, p + 1) - fmax(top, p));
      for (int i = 0; i < width * 4; i++) sum[i] += line[i] * part;
    }
    for (int i = 0; i < width * 4; i++) to[i] = (uint8_t)lrintf(fminf(sum[i] * share, 255));
  }
}
