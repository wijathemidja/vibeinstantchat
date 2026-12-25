// Runs the picture check: a small vision transformer (ViT-Tiny, 384 px).
// Plain C, so that both kinds of phone and the tests run the same code and no
// machine learning library is needed. tools/look_model.py makes the weights.
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

void mc_wipe(uint8_t *p, size_t len);

enum { SIDE = 384, PATCH = 16, GRID = SIDE / PATCH, T = GRID * GRID + 1, D = 192, H = 3, HD = D / H, M = 4 * D, L = 12 };

// Matrices are stored one row per input, which suits run().
typedef struct {
  float norm1_w[D], norm1_b[D], qkv_w[D][3 * D], qkv_b[3 * D], proj_w[D][D], proj_b[D];
  float norm2_w[D], norm2_b[D], fc1_w[D][M], fc1_b[M], fc2_w[M][D], fc2_b[D];
} Block;

typedef struct {
  float patch_w[3 * PATCH * PATCH][D], patch_b[D], cls[D], pos[T][D];
  Block block[L];
  float norm_w[D], norm_b[D], head_w[D][2], head_b[2];
} Model;

typedef struct {
  float patch[T - 1][3 * PATCH * PATCH], x[T][D], y[T][D], wide[T][M], qkv[T][3 * D];
  float q[T][HD], k[HD][T], v[T][HD], score[T][T], mix[T][HD];
} Work;

static Model *model;

static float half(uint16_t h) {
  uint32_t sign = (uint32_t)(h & 0x8000) << 16, e = (h >> 10) & 31, m = h & 1023;
  if (e == 0) return (sign ? -1.0f : 1.0f) * (float)m * 0x1p-24f;
  union { uint32_t i; float f; } u = {sign | (e == 31 ? 0x7f800000u : (e + 112) << 23) | m << 13};
  return u.f;
}

// Takes the weights as 16-bit floats in the order of Model. Returns 0 if good.
int mc_look_load(const uint8_t *in, size_t len) {
  if (model) return 0;
  size_t n = sizeof(Model) / sizeof(float);
  if (len != n * 2) return -1;
  float *out = malloc(sizeof(Model));
  if (!out) return -1;
  for (size_t i = 0; i < n; i++) out[i] = half((uint16_t)(in[2 * i] | in[2 * i + 1] << 8));
  model = (Model *)out;
  return 0;
}

// out[rows][n_out] = in[rows][n_in] * w[n_in][n_out] + b
static void run(const float *restrict in, const float *restrict w, const float *restrict b,
                float *restrict out, int rows, int n_in, int n_out) {
  for (int r = 0; r < rows; r++, in += n_in, out += n_out) {
    for (int o = 0; o < n_out; o++) out[o] = b ? b[o] : 0;
    int i = 0;
    for (; i + 8 <= n_in; i += 8) {
      const float *restrict p = w + (size_t)i * n_out;
      const float a0 = in[i], a1 = in[i + 1], a2 = in[i + 2], a3 = in[i + 3];
      const float a4 = in[i + 4], a5 = in[i + 5], a6 = in[i + 6], a7 = in[i + 7];
      for (int o = 0; o < n_out; o++)
        out[o] += a0 * p[o] + a1 * p[o + n_out] + a2 * p[o + 2 * n_out] + a3 * p[o + 3 * n_out] +
                  a4 * p[o + 4 * n_out] + a5 * p[o + 5 * n_out] + a6 * p[o + 6 * n_out] + a7 * p[o + 7 * n_out];
    }
    for (; i < n_in; i++)
      for (int o = 0; o < n_out; o++) out[o] += in[i] * w[(size_t)i * n_out + o];
  }
}

static void norm(const float *restrict in, const float *restrict w, const float *restrict b, float *restrict out, int rows) {
  for (int r = 0; r < rows; r++, in += D, out += D) {
    float mean = 0, var = 0;
    for (int i = 0; i < D; i++) mean += in[i];
    mean /= D;
    for (int i = 0; i < D; i++) var += (in[i] - mean) * (in[i] - mean);
    float s = 1 / sqrtf(var / D + 1e-6f);
    for (int i = 0; i < D; i++) out[i] = (in[i] - mean) * s * w[i] + b[i];
  }
}

// e^x for x <= 0. Written out so that the compiler can do several at once.
static inline float fast_exp(float x) {
  x = x < -80 ? -80 : x;
  float n = (float)(int)(x * 1.44269504f - 0.5f), r = x - n * 0.693145752f - n * 1.42860677e-6f;
  float p = 1 + r * (1 + r * (0.5f + r * (0.166666667f + r * (0.0416666667f + r * (0.00833333333f + r * 0.00138888889f)))));
  union { int32_t i; float f; } u = {((int32_t)n + 127) << 23};
  return p * u.f;
}

static void add(float *restrict to, const float *restrict from, int n) {
  for (int i = 0; i < n; i++) to[i] += from[i];
}

// GELU.
static void bend(float *x, int n) {
  for (int i = 0; i < n; i++) x[i] *= 0.5f + 0.5f * erff(x[i] * 0.707106781f);
}

static void attend(const Block *b, Work *w) {
  run(w->y[0], b->qkv_w[0], b->qkv_b, w->qkv[0], T, D, 3 * D);
  for (int h = 0; h < H; h++) {
    for (int t = 0; t < T; t++)
      for (int i = 0; i < HD; i++) {
        w->q[t][i] = w->qkv[t][h * HD + i] * 0.125f;  // 1 / sqrt(HD)
        w->k[i][t] = w->qkv[t][D + h * HD + i];
        w->v[t][i] = w->qkv[t][2 * D + h * HD + i];
      }
    run(w->q[0], w->k[0], NULL, w->score[0], T, HD, T);
    for (int t = 0; t < T; t++) {
      float *restrict s = w->score[t], top = s[0], sum = 0;
      for (int i = 1; i < T; i++) top = s[i] > top ? s[i] : top;
      for (int i = 0; i < T; i++) s[i] = fast_exp(s[i] - top);
      for (int i = 0; i < T; i++) sum += s[i];
      for (int i = 0; i < T; i++) s[i] /= sum;
    }
    run(w->score[0], w->v[0], NULL, w->mix[0], T, T, HD);
    for (int t = 0; t < T; t++) memcpy(&w->y[t][h * HD], w->mix[t], sizeof w->mix[t]);
  }
  run(w->y[0], b->proj_w[0], b->proj_b, w->qkv[0], T, D, D);  // qkv is free again
  add(&w->x[0][0], &w->qkv[0][0], T * D);
}

// Whether a picture is one flat colour, such as black. There is nothing to see
// in it, and the model was never taught what to make of that.
static int flat(const uint8_t *rgba) {
  const double n = SIDE * SIDE;
  for (int c = 0; c < 3; c++) {
    double sum = 0, squares = 0;
    for (int i = c; i < SIDE * SIDE * 4; i += 4) {
      sum += rgba[i];
      squares += (double)rgba[i] * rgba[i];
    }
    if (squares / n - sum / n * (sum / n) > 1) return 0;
  }
  return 1;
}

// Looks at one 384 x 384 RGBA picture. Returns how likely it is to show nudity
// or sexual content, from 0 to 1, or -1 if it could not look.
float mc_look(const uint8_t *rgba) {
  const Model *m = model;
  Work *w = m ? malloc(sizeof(Work)) : NULL;
  if (!w) return -1;
  if (flat(rgba)) {
    free(w);
    return 0;
  }
  for (int y = 0; y < SIDE; y++)
    for (int x = 0; x < SIDE; x++)
      for (int c = 0; c < 3; c++)
        w->patch[y / PATCH * GRID + x / PATCH][(c * PATCH + y % PATCH) * PATCH + x % PATCH] =
            rgba[(y * SIDE + x) * 4 + c] / 127.5f - 1;
  memcpy(w->x[0], m->cls, sizeof m->cls);
  run(w->patch[0], m->patch_w[0], m->patch_b, w->x[1], T - 1, 3 * PATCH * PATCH, D);
  add(&w->x[0][0], &m->pos[0][0], T * D);
  for (int l = 0; l < L; l++) {
    const Block *b = &m->block[l];
    norm(w->x[0], b->norm1_w, b->norm1_b, w->y[0], T);
    attend(b, w);
    norm(w->x[0], b->norm2_w, b->norm2_b, w->y[0], T);
    run(w->y[0], b->fc1_w[0], b->fc1_b, w->wide[0], T, D, M);
    bend(&w->wide[0][0], T * M);
    run(w->wide[0], b->fc2_w[0], b->fc2_b, w->y[0], T, M, D);
    add(&w->x[0][0], &w->y[0][0], T * D);
  }
  float out[2];
  norm(w->x[0], m->norm_w, m->norm_b, w->y[0], 1);
  run(w->y[0], m->head_w[0], m->head_b, out, 1, D, 2);
  mc_wipe((uint8_t *)w, sizeof *w);
  free(w);
  float p = 1 / (1 + expf(out[1] - out[0]));
  return p >= 0 && p <= 1 ? p : -1;
}
