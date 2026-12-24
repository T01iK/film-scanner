// Picture processing: joining exposures, evening out the light, live view and finished picture. No USB in here.
#include "scanner.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

static inline float clamp01(float x) { return x < 0 ? 0 : x > 1 ? 1 : x; }

int fs_highlight(const uint8_t *raw) {
    int hist[256] = {0}, n = 0;
    for (int y = 0; y < FS_H; y += 3)
        for (int x = y % 2; x < FS_W; x += 3) { hist[raw[y * FS_W + x]]++; n++; }
    int left = n / 200;                                 // 0.5 % may be brighter
    for (int v = 255; v > 0; v--) if ((left -= hist[v]) < 0) return v;
    return 0;
}

// Colour of a sensor pixel: 0 red, 1 green, 2 blue
static inline int colour(int x, int y) { return (x ^ y) & 1 ? 1 : y & 1 ? 0 : 2; }

void fs_merge(const uint32_t *const *sums, const float *times, const int *frames, int count, float *out) {
    float k = 1.f / frames[0];
    float black = 4.5f;                                  // sensor output without light
    for (int i = 0; i < FS_N; i++) out[i] = sums[0][i] * k;
    for (int e = 1; e < count; e++) {
        // The sensor is linear, so picture = a * longer + b. Fit a and b for each colour where the longer one is well exposed.
        const uint32_t *l = sums[e];
        k = 1.f / frames[e];
        double n[3] = {0}, sx[3] = {0}, sy[3] = {0}, sxx[3] = {0}, sxy[3] = {0}, want = 1 / times[e];
        for (int y = 0; y < FS_H; y += 3) for (int x = y % 2; x < FS_W; x += 3) {
            int i = y * FS_W + x, c = colour(x, y);
            double p = l[i] * k, q = out[i];
            if (p < 30 || p > 200) continue;
            n[c]++; sx[c] += p; sy[c] += q; sxx[c] += p * p; sxy[c] += p * q;
        }
        float a[3], b[3];
        for (int c = 0; c < 3; c++) {
            a[c] = want; b[c] = black * (1 - want);
            double det = n[c] * sxx[c] - sx[c] * sx[c];
            if (n[c] < 1000 || det < 1) continue;
            double s = (n[c] * sxy[c] - sx[c] * sy[c]) / det, o = (sy[c] - s * sx[c]) / n[c];
            if (s > 0.5 * want && s < 2 * want && o > -2 && o < 8) { a[c] = s; b[c] = o; }
        }
        if (e == 1) black = fminf(fmaxf(b[1] / (1 - a[1]), 3.5f), 5.5f);     // both exposures meet at the black level
        for (int y = 0; y < FS_H; y++) for (int x = 0; x < FS_W; x++) {
            int i = y * FS_W + x, c = colour(x, y);
            float p = l[i] * k, w = clamp01((235 - p) / 40);     // 0 = the longer exposure is too bright here
            out[i] = w * (a[c] * p + b[c]) + (1 - w) * out[i];
        }
    }
    for (int i = 0; i < FS_N; i++) out[i] = (out[i] - black) / (255 - black);
}

static int cmpf(const void *a, const void *b) { float x = *(const float *)a, y = *(const float *)b; return (x > y) - (x < y); }

bool fs_light(const float *raw, float *light, float *falloff) {
    enum { N = FS_LW * FS_LH };
    static float v[3][8192];
    float *m = malloc(sizeof(float) * FS_LN);
    for (int cy = 0; cy < FS_LH; cy++) for (int cx = 0; cx < FS_LW; cx++) {
        int n[3] = {0};
        for (int y = cy * FS_H / FS_LH; y < (cy + 1) * FS_H / FS_LH; y++)
            for (int x = cx * FS_W / FS_LW; x < (cx + 1) * FS_W / FS_LW; x++) { int c = colour(x, y); v[c][n[c]++] = raw[y * FS_W + x]; }
        // The median ignores dust
        for (int c = 0; c < 3; c++) { qsort(v[c], n[c], sizeof(float), cmpf); m[3 * (cy * FS_LW + cx) + c] = fmaxf(v[c][n[c] / 2], 0.001f); }
    }
    // Lamp light changes slowly across the picture. A photo, or the edge of a film, does not.
    int jumps = 0, pairs = 0;
    for (int cy = 1; cy < FS_LH - 1; cy++) for (int cx = 1; cx < FS_LW - 2; cx++) {
        float a = m[3 * (cy * FS_LW + cx) + 1], b = m[3 * (cy * FS_LW + cx + 1) + 1], d = m[3 * ((cy == FS_LH - 2 ? cy - 1 : cy + 1) * FS_LW + cx) + 1];
        pairs += 2; jumps += (fabsf(a / b - 1) > 0.06f) + (fabsf(a / d - 1) > 0.06f);
    }
    bool ok = jumps * 50 < pairs;
    float lo = 9, hi = 0;
    for (int cy = 0; cy < FS_LH; cy++) for (int cx = 0; cx < FS_LW; cx++) for (int c = 0; c < 3; c++) {
        float s = light[3 * (cy * FS_LW + cx) + c] = m[3 * (cy * FS_LW + cx) + c];
        if (c == 1) { lo = fminf(lo, s); hi = fmaxf(hi, s); }
    }
    *falloff = 1 - lo / hi;
    free(m);
    return ok && lo > 0.3f * hi;
}

void fs_level(float *raw, const float *light) {
    if (!light) return;
    float least[3] = {9, 9, 9};
    for (int i = 0; i < FS_LN; i++) least[i % 3] = fminf(least[i % 3], light[i]);
    for (int c = 0; c < 3; c++) least[c] *= 0.9f;
    for (int y = 0; y < FS_H; y++) {
        float fy = (y + 0.5f) * FS_LH / FS_H - 0.5f; int iy = fy < 0 ? 0 : fy > FS_LH - 2 ? FS_LH - 2 : (int)fy; fy -= iy;   // continues past the outer points
        for (int x = 0; x < FS_W; x++) {
            int c = colour(x, y);
            float fx = (x + 0.5f) * FS_LW / FS_W - 0.5f; int ix = fx < 0 ? 0 : fx > FS_LW - 2 ? FS_LW - 2 : (int)fx; fx -= ix;
            const float *p = light + 3 * (iy * FS_LW + ix) + c, *q = p + 3 * FS_LW;
            float g = (1 - fy) * ((1 - fx) * p[0] + fx * p[3]) + fy * ((1 - fx) * q[0] + fx * q[3]);
            raw[y * FS_W + x] *= least[c] / fmaxf(g, least[c]);   // never brighter than before, so nothing is blown out
        }
    }
}

static float density(float x) { return -log10f(x < 0.002f ? 0.002f : x); }

// Works out black point, white point and mid-tones from n samples of each colour (sorts them).
static void measure(float *v[3], int n, fs_film film, fs_look *k) {
    float mid[3], m = 0;
    for (int c = 0; c < 3; c++) {
        qsort(v[c], n, sizeof(float), cmpf);
        k->lo[c] = v[c][(int)(n * 0.004)]; k->hi[c] = v[c][(int)(n * 0.996)]; mid[c] = v[c][n / 2];
    }
    k->g = 1;
    if (film == FS_SLIDE) {
        // Keep the colours of the slide: one range for all channels
        float l = fminf(k->lo[0], fminf(k->lo[1], k->lo[2])), t = fmaxf(k->hi[0], fmaxf(k->hi[1], k->hi[2]));
        if (t - l < 0.05f) t = l + 0.05f;
        for (int c = 0; c < 3; c++) { k->lo[c] = l; k->hi[c] = t; }
        return;
    }
    for (int c = 0; c < 3; c++) {
        if (k->hi[c] - k->lo[c] < 0.25f) k->hi[c] = k->lo[c] + 0.25f;
        m += clamp01((mid[c] - k->lo[c]) / (k->hi[c] - k->lo[c])) / 3;
    }
    // Lift or lower the middle tones towards normal brightness, but keep dark scenes dark
    float g = logf(0.42f) / logf(fminf(fmaxf(m, 0.05f), 0.95f));
    k->g = fminf(fmaxf(g, 0.65f), 1.5f);
}

// Density (negatives) or linear brightness (slides) of one colour to finished sRGB, 0...1
static inline float finish(float x, int c, fs_film film, const fs_look *k, float g) {
    float t = clamp01((x - k->lo[c]) / (k->hi[c] - k->lo[c]));
    if (film == FS_SLIDE) t = t <= 0.0031308f ? 12.92f * t : 1.055f * powf(t, 1 / 2.4f) - 0.055f;
    t = powf(t, g);
    return film == FS_SLIDE ? t : t + 0.35f * t * (1 - t) * (2 * t - 1);     // slight S curve
}

static inline float grey(const float *p) { return 0.25f * p[0] + 0.5f * p[1] + 0.25f * p[2]; }

// Turns linear RGB into the finished picture, in place, 0...1 sRGB.
static void tone(float *p, int w, int h, fs_film film, float brightness) {
    int n = w * h;
    if (film == FS_SLIDE) for (int i = 0; i < 3 * n; i++) p[i] = clamp01(p[i]);
    else for (int i = 0; i < 3 * n; i++) p[i] = density(p[i]);
    if (film == FS_BW_NEG) for (int i = 0; i < n; i++) p[3 * i] = p[3 * i + 1] = p[3 * i + 2] = grey(p + 3 * i);
    // Look at the middle of the picture only
    int x0 = w / 12, x1 = w - x0, y0 = h / 12, y1 = h - y0, st = (int)sqrt((double)(x1 - x0) * (y1 - y0) / 40000) + 1, k = 0;
    float *v[3];
    for (int c = 0; c < 3; c++) v[c] = malloc(sizeof(float) * (size_t)((x1 - x0) / st + 1) * ((y1 - y0) / st + 1));
    for (int y = y0; y < y1; y += st) for (int x = x0; x < x1; x += st, k++) for (int c = 0; c < 3; c++) v[c][k] = p[3 * (y * w + x) + c];
    fs_look look = {0};
    measure(v, k, film, &look);
    for (int c = 0; c < 3; c++) free(v[c]);
    float g = look.g * exp2f(-brightness);
    for (int i = 0; i < 3 * n; i++) p[i] = finish(p[i], i % 3, film, &look, g);
}

static inline uint8_t byte(float x) { return x < 0 ? 0 : x > 255 ? 255 : (uint8_t)(x + 0.5f); }

int fs_preview(const uint8_t *in, fs_film film, float brightness, fs_look *look, uint8_t *rgbx) {
    // The scanner sends brightness and colour difference with its own gamma; undo both, roughly.
    float value[256];
    for (int i = 0; i < 256; i++) {
        float x = powf(clamp01((i - 12) / 243.f), 2.2f);
        value[i] = film == FS_SLIDE ? x : density(x);
    }
    int hist[256] = {0};
    for (int i = 0; i < FS_PW * FS_PH; i++) {
        const uint8_t *q = in + (i & ~1) * 2;
        float y = q[2 * (i & 1)], u = q[1] - 128.f, v = q[3] - 128.f;
        uint8_t *o = rgbx + 4 * i;
        o[0] = byte(y + 1.402f * v); o[1] = byte(y - 0.344f * u - 0.714f * v); o[2] = byte(y + 1.772f * u); o[3] = 255;
        hist[o[0] > o[2] ? (o[0] > o[1] ? o[0] : o[1]) : (o[2] > o[1] ? o[2] : o[1])]++;
    }
    int top = 255;
    for (int left = FS_PW * FS_PH / 200; top > 0 && (left -= hist[top]) >= 0; top--);

    enum { ST = 4, MAX = (FS_PW / ST + 1) * (FS_PH / ST + 1) };
    static _Thread_local float a[3][MAX];
    float *v[3] = {a[0], a[1], a[2]};
    int n = 0;
    for (int y = FS_PH / 12; y < FS_PH - FS_PH / 12; y += ST)
        for (int x = FS_PW / 12; x < FS_PW - FS_PW / 12; x += ST, n++) {
            const uint8_t *o = rgbx + 4 * (y * FS_PW + x);
            float d[3] = {value[o[0]], value[o[1]], value[o[2]]};
            if (film == FS_BW_NEG) d[0] = d[1] = d[2] = grey(d);
            for (int c = 0; c < 3; c++) v[c][n] = d[c];
        }
    fs_look now = {0};
    measure(v, n, film, &now);
    float k = look->set && look->film == (int)film ? 0.25f : 1;       // follow slowly, so that it does not flicker
    for (int c = 0; c < 3; c++) { look->lo[c] += k * (now.lo[c] - look->lo[c]); look->hi[c] += k * (now.hi[c] - look->hi[c]); }
    look->g += k * (now.g - look->g);
    look->film = film; look->set = true;

    float g = look->g * exp2f(-brightness);
    if (film == FS_BW_NEG) {
        uint8_t t[1024];                                              // densities 0...2.7
        for (int i = 0; i < 1024; i++) t[i] = byte(255 * finish(i * 2.7f / 1023, 0, film, look, g));
        for (int i = 0; i < FS_PW * FS_PH; i++) {
            uint8_t *o = rgbx + 4 * i;
            float d[3] = {value[o[0]], value[o[1]], value[o[2]]};
            o[0] = o[1] = o[2] = t[(int)(grey(d) * (1023 / 2.7f))];
        }
    } else {
        uint8_t t[3][256];
        for (int c = 0; c < 3; c++) for (int i = 0; i < 256; i++) t[c][i] = byte(255 * finish(value[i], c, film, look, g));
        for (int i = 0; i < FS_PW * FS_PH; i++) for (int c = 0; c < 3; c++) rgbx[4 * i + c] = t[c][rgbx[4 * i + c]];
    }
    return top;
}

static inline int mirror(int i, int n) { return i < 0 ? -i : i >= n ? 2 * n - 2 - i : i; }

void fs_develop(const float *in, fs_film film, float brightness, uint16_t *rgb) {
    float *r = malloc(sizeof(float) * FS_N), *p = malloc(sizeof(float) * 3 * FS_N);
    // Single stuck sensor pixels: far outside the range of all eight neighbours of the same colour
    for (int y = 0; y < FS_H; y++)
        for (int x = 0; x < FS_W; x++) {
            float mn = 9, mx = -9, s = 0, v = in[y * FS_W + x];
            for (int j = -2; j <= 2; j += 2) for (int i = -2; i <= 2; i += 2) {
                if (!i && !j) continue;
                float q = in[mirror(y + j, FS_H) * FS_W + mirror(x + i, FS_W)];
                if (q < mn) mn = q;
                if (q > mx) mx = q;
                s += q;
            }
            r[y * FS_W + x] = (v > mx * 1.25f + 0.01f || v < mn * 0.75f - 0.01f) ? s / 8 : v;
        }
    // The colours must be about equally bright for the next step, or the mosaic shows up as a fine grid
    float gain[3], *v = malloc(sizeof(float) * (FS_N / 16));
    for (int c = 0; c < 3; c++) {
        int k = 0;
        for (int y = FS_H / 8 * 2 + (c == 0); y < FS_H * 3 / 4; y += 4)
            for (int x = FS_W / 8 * 2 + (c < 2); x < FS_W * 3 / 4; x += 4) v[k++] = r[y * FS_W + x];
        qsort(v, k, sizeof(float), cmpf);
        gain[c] = 0.3f / fmaxf(v[k / 2], 0.003f);
    }
    free(v);
    for (int y = 0; y < FS_H; y++)
        for (int x = 0; x < FS_W; x++) r[y * FS_W + x] *= gain[colour(x, y)];
    // Colour from the sensor mosaic (blue top left, red bottom right), Malvar-He-Cutler
    for (int y = 0; y < FS_H; y++)
        for (int x = 0; x < FS_W; x++) {
            #define P(i, j) r[mirror(y + (j), FS_H) * FS_W + mirror(x + (i), FS_W)]
            float *o = p + 3 * (y * FS_W + x), c = P(0, 0);
            float h1 = P(-1, 0) + P(1, 0), v1 = P(0, -1) + P(0, 1), h2 = P(-2, 0) + P(2, 0), v2 = P(0, -2) + P(0, 2);
            float dg = P(-1, -1) + P(1, -1) + P(-1, 1) + P(1, 1);
            #undef P
            if ((x ^ y) & 1) {
                float alongRow = (5 * c + 4 * h1 - dg - h2 + 0.5f * v2) / 8;
                float alongCol = (5 * c + 4 * v1 - dg - v2 + 0.5f * h2) / 8;
                bool blueRow = !(y & 1);
                o[1] = c;
                o[0] = blueRow ? alongCol : alongRow;
                o[2] = blueRow ? alongRow : alongCol;
            } else {
                float g = (4 * c + 2 * (h1 + v1) - h2 - v2) / 8;
                float q = (6 * c + 2 * dg - 1.5f * (h2 + v2)) / 8;
                bool red = y & 1;
                o[1] = g;
                o[0] = red ? c : q;
                o[2] = red ? q : c;
            }
        }
    free(r);
    for (int i = 0; i < 3 * FS_N; i++) p[i] /= gain[i % 3];
    tone(p, FS_W, FS_H, film, brightness);
    for (int i = 0; i < 3 * FS_N; i++) rgb[i] = (uint16_t)(clamp01(p[i]) * 65535 + 0.5f);
    free(p);
}
