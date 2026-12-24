// SilverCrest SND 3600 B1 film scanner (Sonix 0c45:6353): USB access and picture processing.
#pragma once
#include <stdint.h>
#include <stdbool.h>

#define FS_W 2368
#define FS_H 1576
#define FS_N (FS_W * FS_H)

typedef enum { FS_COLOR_NEG = 0, FS_BW_NEG = 1, FS_SLIDE = 2 } fs_film;

typedef struct fs_dev fs_dev;
// The scanner has two modes. Live: small processed pictures, about 23 a second. Full: raw sensor data, 5 a second.
// `data` is FS_LIVE or FS_N bytes and only valid during the call, which is made on the USB thread.
typedef void (*fs_frame_cb)(void *ctx, const uint8_t *data, bool full);
typedef void (*fs_event_cb)(void *ctx, int event);           // 1 = button on the scanner, 2 = scanner unplugged

fs_dev *fs_open(fs_frame_cb frame, fs_event_cb event, void *ctx, const char **error);
bool fs_start(fs_dev *d, bool full, int units);              // starts or switches the mode; not from a callback
void fs_set_exposure(fs_dev *d, int units);                  // 0.1 ms steps, 1...5000
void fs_close(fs_dev *d);

// Brightness (0...255) that nearly the whole frame stays below; used to set the exposure.
int fs_highlight(const uint8_t *raw);

// Joins several exposures, shortest first, into one linear picture, 0...1. Each is a sum of frames[i] frames;
// `times` is how much longer than the first one it was exposed. The chip keeps raising red and blue while it sends
// full pictures (its white balance runs away), so every colour is matched to the first exposure on its own.
void fs_merge(const uint32_t *const *sums, const float *times, const int *frames, int count, float *out);

// How brightly the lamp shines in each part of the picture, for red, green and blue. Measured from a picture
// taken without film; returns false if there seems to be film in the scanner. `falloff` is how much darker
// the darkest part is than the brightest, 0...1.
#define FS_LW 37
#define FS_LH 25
#define FS_LN 2775                                          // FS_LW * FS_LH * 3
bool fs_light(const float *raw, float *light, float *falloff);
// Evens out the light in a linear picture; the colours as a whole stay as they are. Does nothing without a measurement (NULL).
void fs_level(float *raw, const float *light);

// Live picture: FS_PW x FS_PH, 8 bit RGBX. `look` keeps the tone steady from picture to picture; start with zeros.
// Returns the brightness (0...255) that nearly the whole frame stays below.
#define FS_PW 592
#define FS_PH 392
#define FS_LIVE 464128                                       // FS_PW * FS_PH * 2
typedef struct { float lo[3], hi[3], g; int film; bool set; } fs_look;
int fs_preview(const uint8_t *yuyv, fs_film film, float brightness, fs_look *look, uint8_t *rgbx);

// Full picture: FS_W x FS_H, 16 bit RGB, sRGB.
void fs_develop(const float *raw, fs_film film, float brightness, uint16_t *rgb);
