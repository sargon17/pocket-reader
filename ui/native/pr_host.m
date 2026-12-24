// The glue `pkg/ui` has no public way to give: a Metal renderer on Swift's own CAMetalLayer, the
// calls back into Swift, and the covers. The frames come from Blood's headless shell (src/exports.blood).
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#include <stdatomic.h>

// pkg/ui/mac/ui_abi.h, the part used here. The package's own header is not on this package's path.
typedef struct UiMetal UiMetal;
UiMetal *ui_metal_create(void *layer, uint32_t w, uint32_t h, float scale, bool headless);
void ui_metal_resize(UiMetal *m, uint32_t w, uint32_t h, float scale);
uint64_t ui_metal_render_frame(UiMetal *m, const void *quads, uint32_t quad_count, const void *tris, uint32_t tri_count,
                               const void *icons, uint32_t icon_count, const void *runs, uint32_t run_count, const uint8_t *text,
                               uint64_t text_len, const void *strokes, uint32_t stroke_count, const void *images, uint32_t image_count,
                               const void *clips, uint32_t clip_count, float sidebar_w_pt, uint32_t flags);
bool ui_metal_register_face(UiMetal *m, uint32_t face, const uint8_t *spec, uint64_t len, uint32_t weight);
uint32_t ui_metal_upload_image(UiMetal *m, uint32_t image, const uint8_t *rgba, uint64_t len, uint32_t w, uint32_t h);
void ui_metal_release_image(UiMetal *m, uint32_t image);
void ui_metal_set_icon_ready_cb(UiMetal *m, void (*cb)(void *), void *ctx);
void ui_metal_destroy(UiMetal *m);

typedef void (*PRWake)(void *ctx);
typedef void (*PREvent)(void *ctx, uint32_t kind, int64_t a, int64_t b, const char *text);

/// The renderer's image slots are 1...256.
enum { SLOTS = 256 };

typedef NS_ENUM(uint32_t, CoverState) { CoverPending = 0, CoverReady = 1, CoverFailed = 2 };

/// One decoded cover: made on the main thread, filled in on the decode queue, uploaded on the main thread.
@interface PRCover : NSObject {
@public
    _Atomic uint32_t decoded; // 0 decoding, 1 pixels in, 2 failed
    CoverState state;
    uint32_t slot, w, h;
    float sourceW, sourceH;
    uint64_t used;
    NSData *pixels;
}
@end
@implementation PRCover
@end

@interface PRHost : NSObject {
@public
    UiMetal *metal;
    PRWake wake;
    void *ctx;
    _Atomic bool dead;
    NSMutableDictionary<NSString *, PRCover *> *covers;
    PRCover *slots[SLOTS + 1];
    dispatch_queue_t queue;
    uint64_t tick;
}
@end
@implementation PRHost
@end

static void icon_ready(void *ctx) {
    PRHost *h = (__bridge PRHost *)ctx;
    if (!atomic_load(&h->dead)) h->wake(h->ctx);
}

uint64_t pr_host_create(uint64_t layer, uint32_t w, uint32_t hgt, float scale, uint64_t wake, uint64_t ctx) {
    PRHost *h = [PRHost new];
    h->metal = ui_metal_create((void *)layer, w, hgt, scale, false);
    if (!h->metal) return 0;
    h->wake = (PRWake)wake;
    h->ctx = (void *)ctx;
    h->covers = [NSMutableDictionary new];
    h->queue = dispatch_queue_create("pocketreader.covers", DISPATCH_QUEUE_CONCURRENT);
    void *raw = (void *)CFBridgingRetain(h);
    ui_metal_set_icon_ready_cb(h->metal, icon_ready, raw);
    return (uint64_t)raw;
}

void pr_host_destroy(uint64_t host) {
    PRHost *h = CFBridgingRelease((void *)host);
    atomic_store(&h->dead, true);
    ui_metal_set_icon_ready_cb(h->metal, NULL, NULL);
    ui_metal_destroy(h->metal);
    h->metal = NULL;
}

void pr_host_resize(uint64_t host, uint32_t w, uint32_t hgt, float scale) {
    ui_metal_resize(((__bridge PRHost *)(void *)host)->metal, w, hgt, scale);
}

uint64_t pr_host_font(uint64_t host, uint32_t face, const uint8_t *spec, size_t len, uint32_t weight) {
    return ui_metal_register_face(((__bridge PRHost *)(void *)host)->metal, face, spec, len, weight);
}

uint64_t pr_host_present(uint64_t host, const void *quads, size_t nq, const void *tris, size_t nt, const void *icons, size_t ni,
                         const void *runs, size_t nr, const uint8_t *text, size_t nx, const void *strokes, size_t ns,
                         const void *images, size_t nm, const void *clips, size_t nc) {
    return ui_metal_render_frame(((__bridge PRHost *)(void *)host)->metal, quads, (uint32_t)nq, tris, (uint32_t)nt, icons, (uint32_t)ni,
                                 runs, (uint32_t)nr, text, nx, strokes, (uint32_t)ns, images, (uint32_t)nm, clips, (uint32_t)nc, 0,
                                 1u << 2 /* every glyph now: no line of the page may come a frame late */);
}

/// Hands one event to Swift. `text` is copied to a C string; `has_text` tells an empty one from none.
void pr_host_emit(uint64_t fn, uint64_t ctx, uint32_t kind, int64_t a, int64_t b, const uint8_t *text, size_t len, bool has_text) {
    if (!has_text) {
        ((PREvent)fn)((void *)ctx, kind, a, b, NULL);
        return;
    }
    char *s = malloc(len + 1);
    if (!s) return;
    if (len) memcpy(s, text, len);
    s[len] = 0;
    ((PREvent)fn)((void *)ctx, kind, a, b, s);
    free(s);
}

void pr_host_put_f64(uint64_t at, double v) { if (at) *(double *)at = v; }
void pr_host_put_rect(uint64_t at, float x, float y, float w, float h) {
    if (at) memcpy((void *)at, (float[4]){ x, y, w, h }, sizeof(float[4]));
}
void pr_host_log(const uint8_t *text, size_t len) { fprintf(stderr, "pocket_reader_ui: %.*s\n", (int)len, (const char *)text); }

// MARK: Covers

static void decode(PRHost *h, PRCover *c, NSString *path, uint32_t box_w, uint32_t box_h) {
    @autoreleasepool {
        bool ok = false;
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
        if (src) {
            NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
            float sw = [props[(id)kCGImagePropertyPixelWidth] floatValue], sh = [props[(id)kCGImagePropertyPixelHeight] floatValue];
            if (sw >= 1 && sh >= 1) {
                float k = fminf(box_w / sw, box_h / sh);
                uint32_t w = (uint32_t)fmaxf(1, roundf(sw * k)), hh = (uint32_t)fmaxf(1, roundf(sh * k));
                NSDictionary *opts = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @(MAX(w, hh)) };
                CGImageRef img = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
                NSMutableData *px = [NSMutableData dataWithLength:(size_t)w * hh * 4];
                CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
                CGContextRef cg = CGBitmapContextCreate(px.mutableBytes, w, hh, 8, w * 4, srgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
                if (img && cg) {
                    // Covers are opaque; a see-through one gets white paper under it.
                    CGContextSetRGBFillColor(cg, 1, 1, 1, 1);
                    CGContextFillRect(cg, CGRectMake(0, 0, w, hh));
                    CGContextSetInterpolationQuality(cg, kCGInterpolationHigh);
                    CGContextDrawImage(cg, CGRectMake(0, 0, w, hh), img);
                    uint8_t *p = px.mutableBytes;
                    for (size_t i = 3; i < px.length; i += 4) p[i] = 255;
                    c->pixels = px;
                    c->w = w;
                    c->h = hh;
                    c->sourceW = sw;
                    c->sourceH = sh;
                    ok = true;
                }
                if (cg) CGContextRelease(cg);
                CGColorSpaceRelease(srgb);
                if (img) CGImageRelease(img);
            }
            CFRelease(src);
        }
        atomic_store(&c->decoded, ok ? 1u : 2u);
        if (!atomic_load(&h->dead)) h->wake(h->ctx);
    }
}

/// The cover at `path` fitted in `w` x `h` pixels: its state in the high half, its image slot in the
/// low one. `out` gets the source's size. The first ask starts a decode, whose end wakes Swift.
uint64_t pr_host_cover(uint64_t host, const uint8_t *path, size_t len, uint32_t w, uint32_t hgt, float *out, size_t cap) {
    PRHost *h = (__bridge PRHost *)(void *)host;
    NSString *file = [[NSString alloc] initWithBytes:path length:len encoding:NSUTF8StringEncoding];
    if (!file || cap < 2) return (uint64_t)CoverFailed << 32;
    NSString *key = [NSString stringWithFormat:@"%u|%u|%@", w, hgt, file];
    PRCover *c = h->covers[key];
    if (!c) {
        c = [PRCover new];
        h->covers[key] = c;
        dispatch_async(h->queue, ^{ decode(h, c, file, w, hgt); });
    }
    c->used = ++h->tick;
    uint32_t decoded = atomic_load(&c->decoded);
    if (decoded == 2) c->state = CoverFailed;
    if (decoded == 1 && c->state == CoverPending) {
        uint32_t slot = 0;
        for (uint32_t i = 1; i <= SLOTS && !slot; i++) if (!h->slots[i]) slot = i;
        if (!slot) {
            // All taken: the cover asked for longest ago makes room. It decodes again if it comes back.
            slot = 1;
            for (uint32_t i = 2; i <= SLOTS; i++) if (h->slots[i]->used < h->slots[slot]->used) slot = i;
            [h->covers removeObjectsForKeys:[h->covers allKeysForObject:h->slots[slot]]];
            ui_metal_release_image(h->metal, slot);
        }
        if (ui_metal_upload_image(h->metal, slot, c->pixels.bytes, c->pixels.length, c->w, c->h)) {
            c->slot = slot;
            c->state = CoverReady;
            h->slots[slot] = c;
        } else {
            c->state = CoverFailed;
            h->slots[slot] = nil;
        }
        c->pixels = nil;
    }
    out[0] = c->sourceW;
    out[1] = c->sourceH;
    return (uint64_t)c->state << 32 | c->slot;
}
