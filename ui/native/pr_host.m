// The glue `pkg/ui` has no public way to give: a Metal renderer on Swift's own CAMetalLayer, the
// calls back into Swift, and the pictures (covers, figures, lying books). The frames come from Blood's headless shell (src/exports.blood).
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#include <sys/stat.h>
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
    bool lineArt;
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

// MARK: Pictures

/// How a picture file is put in its box: a cover (all of it, on white), a figure of the page (all of
/// it, clear parts stay clear), or a poster's picture (it fills the box and is cut).
enum { ModeCover = 0, ModeFigure = 1, ModeFill = 2 };

static CGContextRef bitmap(NSMutableData *px, uint32_t w, uint32_t h) {
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cg = CGBitmapContextCreate(px.mutableBytes, w, h, 8, w * 4, srgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(srgb);
    if (cg) CGContextSetInterpolationQuality(cg, kCGInterpolationHigh);
    return cg;
}

/// The renderer takes straight alpha.
static void unpremultiply(NSMutableData *px) {
    uint8_t *p = px.mutableBytes;
    for (size_t i = 0; i < px.length; i += 4) {
        uint32_t a = p[i + 3];
        if (a == 0 || a == 255) continue;
        for (int c = 0; c < 3; c++) p[i + c] = (uint8_t)MIN(255u, (p[i + c] * 255u + a / 2) / a);
    }
}

/// Whether more than a tenth of the picture is clear: a drawing on the page, not a photo.
static bool sees_through(const uint8_t *p, uint32_t w, uint32_t h) {
    size_t clear = 0, n = (size_t)w * h;
    for (size_t i = 0; i < n; i++) clear += p[i * 4 + 3] < 128;
    return clear * 10 > n;
}

static CGImageRef read_image(NSString *path, uint32_t side, float *sw, float *sh) CF_RETURNS_RETAINED {
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!src) return NULL;
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    *sw = [props[(id)kCGImagePropertyPixelWidth] floatValue];
    *sh = [props[(id)kCGImagePropertyPixelHeight] floatValue];
    if ([props[(id)kCGImagePropertyOrientation] intValue] >= 5) { float t = *sw; *sw = *sh; *sh = t; }
    NSDictionary *opts = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @(side),
                            (id)kCGImageSourceCreateThumbnailWithTransform: @YES };
    CGImageRef img = *sw >= 1 && *sh >= 1 ? CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts) : NULL;
    CFRelease(src);
    return img;
}

static bool decode(PRCover *c, NSString *path, uint32_t box_w, uint32_t box_h, uint32_t mode) {
    // The size of the file first: the thumbnail is made at the size it is shown.
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!src) return false;
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    CFRelease(src);
    float w0 = [props[(id)kCGImagePropertyPixelWidth] floatValue], h0 = [props[(id)kCGImagePropertyPixelHeight] floatValue];
    if (w0 < 1 || h0 < 1) return false;
    if ([props[(id)kCGImagePropertyOrientation] intValue] >= 5) { float t = w0; w0 = h0; h0 = t; }
    float k = mode == ModeFill ? fmaxf(box_w / w0, box_h / h0) : fminf(box_w / w0, box_h / h0);
    float dw = fmaxf(1, roundf(w0 * k)), dh = fmaxf(1, roundf(h0 * k));
    uint32_t w = mode == ModeFill ? box_w : (uint32_t)dw, h = mode == ModeFill ? box_h : (uint32_t)dh;
    float sw = 0, sh = 0;
    CGImageRef img = read_image(path, (uint32_t)fminf(fmaxf(dw, dh), 8192), &sw, &sh);
    if (!img) return false;
    NSMutableData *px = [NSMutableData dataWithLength:(size_t)w * h * 4];
    CGContextRef cg = bitmap(px, w, h);
    if (cg) {
        if (mode != ModeFigure) {
            // Covers are opaque; a see-through one gets white paper under it.
            CGContextSetRGBFillColor(cg, 1, 1, 1, 1);
            CGContextFillRect(cg, CGRectMake(0, 0, w, h));
        }
        CGContextDrawImage(cg, CGRectMake((w - dw) / 2, (h - dh) / 2, dw, dh), img);
        CGContextRelease(cg);
        if (mode == ModeFigure) {
            c->lineArt = sees_through(px.bytes, w, h);
            unpremultiply(px);
        }
        c->pixels = px;
        c->w = w;
        c->h = h;
        c->sourceW = sw;
        c->sourceH = sh;
    }
    CGImageRelease(img);
    return cg != NULL;
}

// MARK: Lying books

// A hardcover lying cover up, seen from above. Its light was rendered once in Blender, as the layers in
// Resources/Stage; here a book's own cloth and cover go under them. All sizes are in the bake's points.
static const CGSize kBake = { 220, 300 }, kFace = { 167, 253 };
/// Room around the bake, so a straightened book keeps its shadow.
static const CGFloat kPad = 10;

static NSDictionary *stage_layers(NSString *folder) {
    static NSDictionary *layers;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *found = [NSMutableDictionary new];
        for (NSString *name in @[@"Shadow", @"Cloth", @"Cover", @"Shade", @"Gloss"]) {
            float w, h;
            CGImageRef img = read_image([folder stringByAppendingPathComponent:[name stringByAppendingString:@".png"]], 900, &w, &h);
            if (img) found[name] = CFBridgingRelease(img);
        }
        layers = found;
    });
    return layers;
}

static void hsb(CGFloat h, CGFloat s, CGFloat b, CGFloat out[4]) {
    NSColor *c = [[NSColor colorWithHue:h saturation:s brightness:b alpha:1] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    [c getRed:&out[0] green:&out[1] blue:&out[2] alpha:&out[3]];
}

/// The average colour of the left tenth of a cover: the cloth of the book it is on.
static void edge_color(CGImageRef img, CGFloat out[4]) {
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    CGImageRef edge = CGImageCreateWithImageInRect(img, CGRectMake(0, 0, MAX(1, w / 10), h));
    NSMutableData *px = [NSMutableData dataWithLength:8 * 64 * 4];
    CGContextRef cg = bitmap(px, 8, 64);
    double sum[3] = { 0 };
    if (cg && edge) {
        CGContextDrawImage(cg, CGRectMake(0, 0, 8, 64), edge);
        const uint8_t *p = px.bytes;
        for (int i = 0; i < 8 * 64; i++) for (int c = 0; c < 3; c++) sum[c] += p[i * 4 + c];
    }
    if (cg) CGContextRelease(cg);
    if (edge) CGImageRelease(edge);
    for (int c = 0; c < 3; c++) out[c] = sum[c] / (8 * 64 * 255.0);
    out[3] = 1;
}

/// Draws `text` in `box` (from its top), at most as tall as the box; a smaller size is tried first. Returns the height used.
static CGFloat draw_text(CGContextRef cg, NSString *text, CGFloat size, bool serif, CGFloat weight, CGFloat alpha, CGRect box, CGFloat smallest) {
    CGFloat used = 0;
    for (CGFloat pt = size;; pt -= 1) {
        NSFont *font = [NSFont systemFontOfSize:pt weight:weight];
        NSFontDescriptor *d = serif ? [font.fontDescriptor fontDescriptorWithDesign:NSFontDescriptorSystemDesignSerif] : nil;
        if (d) font = [NSFont fontWithDescriptor:d size:pt];
        NSDictionary *attrs = @{ NSFontAttributeName: font, (id)kCTForegroundColorAttributeName: (id)[NSColor colorWithWhite:1 alpha:alpha].CGColor };
        NSAttributedString *s = [[NSAttributedString alloc] initWithString:text attributes:attrs];
        CTFramesetterRef fs = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)s);
        CFRange fits;
        CGSize need = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRangeMake(0, 0), NULL, CGSizeMake(box.size.width, CGFLOAT_MAX), &fits);
        if (need.height <= box.size.height || pt - 1 < smallest) {
            // Core Text draws upwards: turn the box over.
            CGContextSaveGState(cg);
            CGContextTranslateCTM(cg, box.origin.x, box.origin.y + box.size.height);
            CGContextScaleCTM(cg, 1, -1);
            CGContextSetTextMatrix(cg, CGAffineTransformIdentity);
            CGPathRef path = CGPathCreateWithRect(CGRectMake(0, 0, box.size.width, box.size.height), NULL);
            CTFrameRef frame = CTFramesetterCreateFrame(fs, CFRangeMake(0, 0), path, NULL);
            CTFrameDraw(frame, cg);
            CFRelease(frame);
            CGPathRelease(path);
            CGContextRestoreGState(cg);
            used = MIN(need.height, box.size.height);
            CFRelease(fs);
            return used;
        }
        CFRelease(fs);
    }
}

/// An image in a context whose y runs down.
static void draw_down(CGContextRef cg, CGImageRef img, CGRect r) {
    CGContextSaveGState(cg);
    CGContextTranslateCTM(cg, r.origin.x, r.origin.y + r.size.height);
    CGContextScaleCTM(cg, 1, -1);
    CGContextDrawImage(cg, CGRectMake(0, 0, r.size.width, r.size.height), img);
    CGContextRestoreGState(cg);
}

/// Cuts what was drawn since the layer began to the shape of `mask` (its alpha).
static void keep_inside(CGContextRef cg, CGImageRef mask) {
    CGContextSetBlendMode(cg, kCGBlendModeDestinationIn);
    draw_down(cg, mask, (CGRect){ CGPointZero, kBake });
    CGContextSetBlendMode(cg, kCGBlendModeNormal);
}

/// A book's front, flat: its cover filling the face, or its title in serif on a deep colour.
static void draw_face(CGContextRef cg, CGImageRef cover, NSString *title, NSString *author, CGFloat hue) {
    CGRect face = { CGPointZero, kFace };
    CGContextClipToRect(cg, face);
    if (cover) {
        CGFloat w = CGImageGetWidth(cover), h = CGImageGetHeight(cover), k = MAX(kFace.width / w, kFace.height / h);
        draw_down(cg, cover, CGRectMake((kFace.width - w * k) / 2, (kFace.height - h * k) / 2, w * k, h * k));
        return;
    }
    CGFloat colors[8];
    hsb(hue, .35, .5, colors);
    hsb(hue, .45, .3, colors + 4);
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGGradientRef g = CGGradientCreateWithColorComponents(srgb, colors, NULL, 2);
    CGContextDrawLinearGradient(cg, g, CGPointZero, CGPointMake(kFace.width, kFace.height), 0);
    CGGradientRelease(g);
    CGColorSpaceRelease(srgb);
    CGFloat in = 14, wide = kFace.width - 2 * in;
    draw_text(cg, title, 19, true, NSFontWeightSemibold, 1, CGRectMake(in, in, wide, 158), 11);
    CGFloat low = kFace.height - in - (author.length ? 26 : 0);
    CGContextSetRGBFillColor(cg, 1, 1, 1, .35);
    CGContextFillRect(cg, CGRectMake(in, low - 1, 18, 1));
    if (author.length) draw_text(cg, author, 10, false, NSFontWeightMedium, .7, CGRectMake(in, low + 6, wide, 26), 8);
}

/// The ribbon at the reading place: near the front cover early in the book, near the back late.
static void draw_ribbon(CGContextRef cg, CGFloat progress, uint32_t accent) {
    CGPoint front = { 194.7 / 3, 770.3 / 3 }, back = { 210.4 / 3, 779.6 / 3 }, end = { 203.3 / 3, 895.6 / 3 };
    CGPoint start = { front.x + (back.x - front.x) * progress, front.y + (back.y - front.y) * progress };
    CGFloat dx = end.x - start.x, dy = end.y - start.y, n = hypot(dx, dy), ax = dx / n, ay = dy / n, w = 6;
    CGFloat cx = -ay * w / 2, cy = ax * w / 2;
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, NULL, start.x + cx, start.y + cy);
    CGPathAddLineToPoint(p, NULL, end.x + cx, end.y + cy);
    CGPathAddLineToPoint(p, NULL, end.x - ax * w * .7, end.y - ay * w * .7);
    CGPathAddLineToPoint(p, NULL, end.x - cx, end.y - cy);
    CGPathAddLineToPoint(p, NULL, start.x - cx, start.y - cy);
    CGPathCloseSubpath(p);
    CGFloat r = (accent >> 16 & 255) / 255.0, g = (accent >> 8 & 255) / 255.0, b = (accent & 255) / 255.0;
    CGFloat colors[8] = { r * .75, g * .75, b * .75, 1, r, g, b, 1 };
    CGContextSaveGState(cg);
    CGContextAddPath(cg, p);
    CGContextClip(cg);
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGGradientRef gr = CGGradientCreateWithColorComponents(srgb, colors, NULL, 2);
    CGContextDrawLinearGradient(cg, gr, start, end, 0);
    CGGradientRelease(gr);
    CGColorSpaceRelease(srgb);
    CGContextRestoreGState(cg);
    CGPathRelease(p);
}

/// `src` (premultiplied) turned 5 degrees left and scaled to `w` x `h`: nine samples a pixel, each between
/// four neighbours, so a long straight edge has no steps in it.
static NSMutableData *turn_back(const uint8_t *src, uint32_t sw, uint32_t sh, uint32_t w, uint32_t h) {
    NSMutableData *out = [NSMutableData dataWithLength:(size_t)w * h * 4];
    uint8_t *to = out.mutableBytes;
    float k = (float)sw / w, c = cosf(5 * M_PI / 180), s = sinf(5 * M_PI / 180);
    for (uint32_t y = 0; y < h; y++) for (uint32_t x = 0; x < w; x++, to += 4) {
        float sum[4] = { 0 };
        for (int n = 0; n < 9; n++) {
            float dx = (x + (n % 3 * 2 + 1) / 6.f - w / 2.f) * k, dy = (y + (n / 3 * 2 + 1) / 6.f - h / 2.f) * k;
            float fx = dx * c - dy * s + sw / 2.f - .5f, fy = dx * s + dy * c + sh / 2.f - .5f;
            int ix = (int)floorf(fx), iy = (int)floorf(fy);
            if (ix < 0 || iy < 0 || ix + 1 >= (int)sw || iy + 1 >= (int)sh) continue;
            fx -= ix;
            fy -= iy;
            const uint8_t *p = src + ((size_t)iy * sw + ix) * 4, *q = p + (size_t)sw * 4;
            for (int i = 0; i < 4; i++) sum[i] += (p[i] * (1 - fx) + p[i + 4] * fx) * (1 - fy) + (q[i] * (1 - fx) + q[i + 4] * fx) * fy;
        }
        for (int i = 0; i < 4; i++) to[i] = (uint8_t)lroundf(sum[i] / 9);
    }
    return out;
}

typedef struct { float hue, progress; uint32_t accent; bool straight; } BookLook;

static bool compose_book(PRCover *c, NSArray<NSString *> *said, BookLook look, uint32_t w, uint32_t h) {
    NSDictionary *layers = stage_layers(said[0]);
    if (layers.count < 5) return false;
    #define LAYER(name) ((__bridge CGImageRef)layers[name])
    CGRect all = { CGPointZero, kBake };
    float sw, sh;
    CGImageRef cover = [said[1] length] ? read_image(said[1], 900, &sw, &sh) : NULL;
    // The bake turned the book 5 degrees right. One that stands straight is drawn turned, twice as
    // large, and then turned back as one picture: its layers' edges would not meet if each were turned.
    uint32_t outW = w, outH = h;
    if (look.straight) { w *= 2; h *= 2; }
    NSMutableData *px = [NSMutableData dataWithLength:(size_t)w * h * 4];
    CGContextRef cg = bitmap(px, w, h);
    if (!cg) { if (cover) CGImageRelease(cover); return false; }
    // Points of the bake from the top left, whatever the size in pixels.
    CGContextTranslateCTM(cg, 0, h);
    CGContextScaleCTM(cg, w / (kBake.width + 2 * kPad), -(h / (kBake.height + 2 * kPad)));
    CGContextTranslateCTM(cg, kPad, kPad);
    CGContextSaveGState(cg);
    CGContextSetAlpha(cg, .32);
    draw_down(cg, LAYER(@"Shadow"), all);
    CGContextRestoreGState(cg);
    CGContextFlush(cg);
    // The renderer blends in linear light, where a see-through black is too weak.
    uint8_t *p = px.mutableBytes;
    for (size_t i = 3; i < px.length; i += 4) if (p[i]) p[i] = (uint8_t)lround(255 * (1 - pow(1 - p[i] / 255.0, 2.2)));
    if (look.progress > 0 && look.progress < 1) draw_ribbon(cg, look.progress, look.accent);
    CGContextBeginTransparencyLayer(cg, NULL);
    {
        CGFloat cloth[4];
        if (cover) edge_color(cover, cloth); else hsb(look.hue, .4, .36, cloth);
        CGContextBeginTransparencyLayer(cg, NULL);
        CGContextSetRGBFillColor(cg, cloth[0], cloth[1], cloth[2], 1);
        // Inside the layer's rim: a pixel half covered there would escape the cut.
        CGContextFillRect(cg, CGRectInset(all, 1, 1));
        keep_inside(cg, LAYER(@"Cloth"));
        CGContextEndTransparencyLayer(cg);
        CGContextBeginTransparencyLayer(cg, NULL);
        CGContextSaveGState(cg);
        // The face's corners in the bake are a turned rectangle: an affine map.
        CGFloat x0 = 92.6 / 3, y0 = 10.6 / 3;
        CGContextConcatCTM(cg, CGAffineTransformMake((592 / 3.0 - x0) / kFace.width, (54.3 / 3 - y0) / kFace.width,
                                                     (26.5 / 3 - x0) / kFace.height, (765.5 / 3 - y0) / kFace.height, x0, y0));
        draw_face(cg, cover, said[2], said[3], look.hue);
        CGContextRestoreGState(cg);
        keep_inside(cg, LAYER(@"Cover"));
        CGContextEndTransparencyLayer(cg);
        CGContextSetBlendMode(cg, kCGBlendModeMultiply);
        draw_down(cg, LAYER(@"Shade"), all);
        CGContextSetBlendMode(cg, kCGBlendModeScreen);
        draw_down(cg, LAYER(@"Gloss"), all);
        CGContextSetBlendMode(cg, kCGBlendModeNormal);
    }
    CGContextEndTransparencyLayer(cg);
    if (cover) CGImageRelease(cover);
    CGContextFlush(cg);
    if (look.straight) {
        px = turn_back(px.bytes, w, h, outW, outH);
        w = outW;
        h = outH;
    }
    CGContextRelease(cg);
    unpremultiply(px);
    c->pixels = px;
    c->w = w;
    c->h = h;
    c->sourceW = w;
    c->sourceH = h;
    return true;
    #undef LAYER
}

// MARK: Slots

/// The picture called `key`: its state in the high half, its image slot in the low one. `out` gets the
/// source's size and whether it is line art. The first ask starts `work` on the decode queue, whose end wakes Swift.
static uint64_t picture(PRHost *h, NSString *key, float *out, size_t cap, bool (^work)(PRCover *c)) {
    if (cap < 3) return (uint64_t)CoverFailed << 32;
    PRCover *c = h->covers[key];
    if (!c) {
        c = [PRCover new];
        h->covers[key] = c;
        PRCover *made = c;
        dispatch_async(h->queue, ^{
            @autoreleasepool {
                bool ok = !atomic_load(&h->dead) && work(made);
                atomic_store(&made->decoded, ok ? 1u : 2u);
                if (!atomic_load(&h->dead)) h->wake(h->ctx);
            }
        });
    }
    c->used = ++h->tick;
    uint32_t decoded = atomic_load(&c->decoded);
    if (decoded == 2) c->state = CoverFailed;
    if (decoded == 1 && c->state == CoverPending) {
        uint32_t slot = 0;
        for (uint32_t i = 1; i <= SLOTS && !slot; i++) if (!h->slots[i]) slot = i;
        if (!slot) {
            // All taken: the picture asked for longest ago makes room. It is made again if it comes back.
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
    out[2] = c->lineArt ? 1 : 0;
    return (uint64_t)c->state << 32 | c->slot;
}

/// When the file last changed: part of a picture's name, so a file that came or was replaced is read again.
static long changed_at(NSString *file) {
    struct stat st;
    return stat(file.fileSystemRepresentation, &st) == 0 ? st.st_mtimespec.tv_sec : 0;
}

static NSString *string_of(const uint8_t *s, size_t len) { return [[NSString alloc] initWithBytes:s length:len encoding:NSUTF8StringEncoding]; }

/// The picture file at `path` in a box of `w` x `h` pixels, as `mode` says.
uint64_t pr_host_cover(uint64_t host, const uint8_t *path, size_t len, uint32_t w, uint32_t hgt, uint32_t mode, float *out, size_t cap) {
    NSString *file = string_of(path, len);
    if (!file) return (uint64_t)CoverFailed << 32;
    NSString *key = [NSString stringWithFormat:@"%u|%u|%u|%ld|%@", mode, w, hgt, file.length ? changed_at(file) : 0, file];
    return picture((__bridge PRHost *)(void *)host, key, out, cap, ^bool(PRCover *c) { return decode(c, file, w, hgt, mode); });
}

/// A lying book. `spec` is the folder of the baked layers, the cover's path, the title and the author, with U+001F between them.
uint64_t pr_host_book(uint64_t host, const uint8_t *spec, size_t len, uint32_t w, uint32_t hgt, float hue, float progress, uint32_t accent, bool straight, float *out, size_t cap) {
    NSString *text = string_of(spec, len);
    NSArray<NSString *> *said = [text componentsSeparatedByString:@"\x1f"];
    if (said.count != 4) return (uint64_t)CoverFailed << 32;
    // The ribbon moves in steps of a hundredth: a page turned makes no new picture.
    BookLook look = { hue, progress <= 0 || progress >= 1 ? -1 : fmaxf(roundf(progress * 100) / 100, .001f), accent, straight };
    NSString *key = [NSString stringWithFormat:@"book|%u|%u|%.3f|%.3f|%x|%d|%ld|%@", w, hgt, hue, look.progress, accent, straight, said[1].length ? changed_at(said[1]) : 0, text];
    return picture((__bridge PRHost *)(void *)host, key, out, cap, ^bool(PRCover *c) { return compose_book(c, said, look, w, hgt); });
}
