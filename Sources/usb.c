// USB side: finds the scanner, switches modes, sets the exposure and collects pictures.
#include "scanner.h"
#include <libusb-1.0/libusb.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#define VID 0x0c45
#define PID 0x6353
#define ALT 6            // fastest setting of the video interface
#define PKT 3072
#define NPKT 64
#define NXFER 16

struct fs_dev {
    libusb_context *usb;
    libusb_device_handle *h;
    struct libusb_transfer *iso[NXFER], *irq;
    uint8_t irqbuf[16];
    uint8_t *frame;
    size_t fill, want;   // bytes received, bytes in a whole picture
    bool full, running;
    int fid;
    bool bad, lost;
    volatile bool stop;
    int pending;         // transfers still owned by libusb
    pthread_t thread;
    fs_frame_cb on_frame;
    fs_event_cb on_event;
    void *ctx;
};

static void end_frame(fs_dev *d) {
    if (d->fill == d->want && !d->bad && !d->stop) d->on_frame(d->ctx, d->frame, d->full);
    d->fill = 0;
    d->bad = false;
}

static void lost(fs_dev *d) {
    if (!d->lost && !d->stop) d->on_event(d->ctx, 2);
    d->lost = true;
}

static void resubmit(fs_dev *d, struct libusb_transfer *t) {
    if (!d->stop && !d->lost) {
        int r = libusb_submit_transfer(t);
        if (r == 0) return;
        if (r == LIBUSB_ERROR_NO_DEVICE) lost(d);
    }
    d->pending--;
}

static void LIBUSB_CALL iso_done(struct libusb_transfer *t) {
    fs_dev *d = t->user_data;
    if (t->status == LIBUSB_TRANSFER_NO_DEVICE) lost(d);
    if (t->status == LIBUSB_TRANSFER_COMPLETED) {
        for (int i = 0; i < t->num_iso_packets; i++) {
            struct libusb_iso_packet_descriptor *p = &t->iso_packet_desc[i];
            if (p->status) { d->bad = true; continue; }
            if (p->actual_length < 2) continue;
            uint8_t *b = libusb_get_iso_packet_buffer_simple(t, i);
            unsigned hl = b[0];
            if (hl < 2 || hl > p->actual_length) { d->bad = true; continue; }
            if (d->fid >= 0 && (b[1] & 1) != d->fid && d->fill) end_frame(d);
            d->fid = b[1] & 1;
            if (b[1] & 0x40) d->bad = true;
            size_t n = p->actual_length - hl;
            if (d->fill + n > d->want) d->bad = true;
            else { memcpy(d->frame + d->fill, b + hl, n); d->fill += n; }
            if (b[1] & 2) end_frame(d);
        }
    }
    resubmit(d, t);
}

static void LIBUSB_CALL irq_done(struct libusb_transfer *t) {
    fs_dev *d = t->user_data;
    // UVC status packet: type 2 (video streaming), event 0 (button), value 1 (pressed)
    if (t->status == LIBUSB_TRANSFER_COMPLETED && t->actual_length >= 4 &&
        (t->buffer[0] & 15) == 2 && t->buffer[2] == 0 && t->buffer[3] == 1 && !d->stop)
        d->on_event(d->ctx, 1);
    if (t->status == LIBUSB_TRANSFER_STALL || t->status == LIBUSB_TRANSFER_ERROR) { d->pending--; return; }
    resubmit(d, t);
}

static void *run(void *p) {
    fs_dev *d = p;
    bool cancelled = false;
    while (d->pending > 0) {
        struct timeval tv = {0, 100000};
        libusb_handle_events_timeout(d->usb, &tv);
        if ((d->stop || d->lost) && !cancelled) {
            cancelled = true;
            for (int i = 0; i < NXFER; i++) if (d->iso[i]) libusb_cancel_transfer(d->iso[i]);
            if (d->irq) libusb_cancel_transfer(d->irq);
        }
    }
    return NULL;
}

static int set_cur(fs_dev *d, int unit, int sel, void *data, int len) {
    return libusb_control_transfer(d->h, 0x21, 0x01, sel << 8, unit, data, len, 1000);
}

fs_dev *fs_open(fs_frame_cb frame, fs_event_cb event, void *ctx, const char **error) {
    fs_dev *d = calloc(1, sizeof *d);
    d->on_frame = frame; d->on_event = event; d->ctx = ctx; d->fid = -1;
    d->frame = malloc(FS_N);
    const char *e = "USB is not available.";
    if (libusb_init(&d->usb)) goto fail;
    e = "Scanner not found. Is it plugged in?";
    if (!(d->h = libusb_open_device_with_vid_pid(d->usb, VID, PID))) goto fail;
    e = "Another program is using the scanner.";
    if (libusb_claim_interface(d->h, 0) || libusb_claim_interface(d->h, 1)) goto fail;

    for (int i = 0; i < NXFER; i++) {
        d->iso[i] = libusb_alloc_transfer(NPKT);
        libusb_fill_iso_transfer(d->iso[i], d->h, 0x81, malloc(PKT * NPKT), PKT * NPKT, NPKT, iso_done, d, 0);
        libusb_set_iso_packet_lengths(d->iso[i], PKT);
    }
    d->irq = libusb_alloc_transfer(0);
    libusb_fill_interrupt_transfer(d->irq, d->h, 0x83, d->irqbuf, sizeof d->irqbuf, irq_done, d, 0);
    e = "The scanner does not respond. Unplug it and plug it in again.";
    uint8_t manual = 1, fixed = 0;
    set_cur(d, 0x0100, 2, &manual, 1);
    set_cur(d, 0x0100, 3, &fixed, 1);
    if (fs_start(d, false, 90)) return d;
fail:
    if (error) *error = e;
    if (d->h) fs_close(d);
    else {
        if (d->usb) libusb_exit(d->usb);
        free(d->frame);
        free(d);
    }
    return NULL;
}

static void halt(fs_dev *d) {
    if (!d->running) return;
    d->stop = true;
    pthread_join(d->thread, NULL);
    d->running = false;
    libusb_set_interface_alt_setting(d->h, 1, 0);
}

bool fs_start(fs_dev *d, bool full, int units) {
    halt(d);
    if (d->lost) return false;
    uint32_t interval = full ? 2000000 : 333333;        // 5 or 30 pictures a second
    uint8_t probe[26] = {1, 0, 1, full ? 2 : 1}, exp[4] = {units & 255, units >> 8, 0, 0};
    memcpy(probe + 4, &interval, 4);
    set_cur(d, 0x0100, 4, exp, 4);
    if (set_cur(d, 1, 1, probe, 26) < 0) return false;
    if (libusb_control_transfer(d->h, 0xa1, 0x81, 0x0100, 1, probe, 26, 1000) < 0) return false;
    if (set_cur(d, 1, 2, probe, 26) < 0) return false;
    if (libusb_set_interface_alt_setting(d->h, 1, ALT)) return false;
    d->full = full;
    d->want = full ? FS_N : FS_LIVE;
    d->fill = 0; d->fid = -1; d->bad = false; d->stop = false;
    d->pending = 0;
    for (int i = 0; i < NXFER; i++) if (libusb_submit_transfer(d->iso[i]) == 0) d->pending++;
    if (libusb_submit_transfer(d->irq) == 0) d->pending++;
    d->running = pthread_create(&d->thread, NULL, run, d) == 0;
    return d->running;
}

void fs_set_exposure(fs_dev *d, int units) {
    // Asynchronous, so that it may be called from the frame callback.
    if (units < 1) units = 1;
    if (units > 5000) units = 5000;
    uint8_t *b = malloc(LIBUSB_CONTROL_SETUP_SIZE + 4);
    libusb_fill_control_setup(b, 0x21, 0x01, 0x0400, 0x0100, 4);
    uint8_t v[4] = {units & 255, units >> 8, 0, 0};
    memcpy(b + LIBUSB_CONTROL_SETUP_SIZE, v, 4);
    struct libusb_transfer *t = libusb_alloc_transfer(0);
    libusb_fill_control_transfer(t, d->h, b, NULL, NULL, 1000);
    t->flags = LIBUSB_TRANSFER_FREE_BUFFER | LIBUSB_TRANSFER_FREE_TRANSFER;
    if (libusb_submit_transfer(t)) { t->flags = 0; free(b); libusb_free_transfer(t); }
}

void fs_close(fs_dev *d) {
    if (!d) return;
    halt(d);
    for (int i = 0; i < NXFER; i++) if (d->iso[i]) { free(d->iso[i]->buffer); libusb_free_transfer(d->iso[i]); }
    if (d->irq) libusb_free_transfer(d->irq);
    libusb_release_interface(d->h, 1);
    libusb_release_interface(d->h, 0);
    libusb_close(d->h);
    libusb_exit(d->usb);
    free(d->frame);
    free(d);
}
