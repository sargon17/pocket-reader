// Drives the library through its C header, on a CAMetalLayer of its own, with no window:
//   drive LIB FIXTURES snap OUT.png SCENE WxH light|dark
//   drive LIB FIXTURES check [controls|panel|page|scenes|focus|reentry|parts]
//   drive LIB FIXTURES bench
// WAIT=4 snaps after 4 s, when the bar is gone while it plays. BOOK=parts.txt shows another text of FIXTURES, with its structure (parts-structure.json) if there is one; AT=0 its word. NO_METALLIB=1 refuses the prebuilt shaders, as macOS 14 does.
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <dlfcn.h>
#include <libproc.h>
#include <objc/runtime.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <sys/resource.h>
#include "../../ui/c/include/pocket_reader_ui.h"

#define FNS(X) X(pr_ui_create) X(pr_ui_destroy) X(pr_ui_resize) X(pr_ui_set_appearance) X(pr_ui_frame) X(pr_ui_pointer_move) \
    X(pr_ui_pointer_leave) X(pr_ui_pointer_down) X(pr_ui_pointer_up) X(pr_ui_scroll) X(pr_ui_show_chrome) X(pr_ui_rect) \
    X(pr_ui_set_state) X(pr_ui_set_title_bar) X(pr_ui_set_colors) X(pr_page_set_fonts) X(pr_page_set_structure) X(pr_page_figure) X(pr_page_set_text) X(pr_page_set_style) X(pr_page_set_word)
#define DECL(f) static typeof(f) *p_##f;
FNS(DECL)

// MARK: The layer

/// Keeps the last drawable's texture, so a frame can be read back .
@interface TapLayer : CAMetalLayer
@property (strong) id<MTLTexture> last;
@property BOOL tap;
@end
@implementation TapLayer
- (void)setFramebufferOnly:(BOOL)on { [super setFramebufferOnly:self.tap ? NO : on]; }
- (id<CAMetalDrawable>)nextDrawable {
    id<CAMetalDrawable> d = [super nextDrawable];
    if (self.tap) self.last = d.texture;
    return d;
}
@end

static bool save(TapLayer *layer, NSString *path) {
    id<MTLTexture> t = layer.last;
    if (!t) return false;
    id<MTLDevice> dev = t.device;
    NSUInteger w = t.width, h = t.height, row = w * 4;
    id<MTLBuffer> buf = [dev newBufferWithLength:row * h options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> cb = [[dev newCommandQueue] commandBuffer];
    id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
    [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1)
              toBuffer:buf destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:row * h];
    [e endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    if (t.pixelFormat != MTLPixelFormatBGRA8Unorm && t.pixelFormat != MTLPixelFormatBGRA8Unorm_sRGB) {
        fprintf(stderr, "pixel format %lu not handled\n", (unsigned long)t.pixelFormat);
        return false;
    }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cg = CGBitmapContextCreate(buf.contents, w, h, 8, row, cs, (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGImageRef img = CGBitmapContextCreateImage(cg);
    CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], (CFStringRef)UTTypePNG.identifier, 1, NULL);
    CGImageDestinationAddImage(dst, img, NULL);
    bool ok = CGImageDestinationFinalize(dst);
    CFRelease(dst); CGImageRelease(img); CGContextRelease(cg); CGColorSpaceRelease(cs);
    return ok;
}

// MARK: Events and the window

typedef struct { uint32_t kind; int64_t a, b; char text[64]; bool has_text; } Ev;
static Ev events[4096];
static int event_n;
static void on_event(void *ctx, uint32_t kind, int64_t a, int64_t b, const char *text) {
    if (event_n == 4096) return;
    Ev *e = &events[event_n++];
    *e = (Ev){ .kind = kind, .a = a, .b = b, .has_text = text != NULL };
    if (text) strlcpy(e->text, text, sizeof e->text);
}
static _Atomic int wakes;
static void on_wake(void *ctx) { wakes++; }

static NSString *fixtures;
static NSData *file(NSString *name) { return [NSData dataWithContentsOfFile:[fixtures stringByAppendingPathComponent:name]]; }
static NSString *book;

static void state(PRUi *ui, const char *scene) {
    NSData *d = file([NSString stringWithFormat:@"%s.json", scene]);
    if (!d) { fprintf(stderr, "no fixture %s\n", scene); exit(2); }
    p_pr_ui_set_state(ui, d.bytes, d.length);
}
static void style(PRUi *ui, bool dark, float size) {
    PRColor text = dark ? (PRColor){ 1, 1, 1, .85f } : (PRColor){ 0, 0, 0, .85f };
    PRColor accent = dark ? (PRColor){ 1, .6196f, .0392f, 1 } : (PRColor){ .7608f, .251f, .051f, 1 };
    PRColor bg = dark ? (PRColor){ .0667f, .0667f, .0667f, 1 } : (PRColor){ .9098f, .9098f, .898f, 1 };
    p_pr_ui_set_colors(ui, text, accent, bg);
    // PAPER=1: a page with colours of its own, in a light window or a dark one.
    if (getenv("PAPER")) {
        text = (PRColor){ .29f, .23f, .16f, 1 };
        bg = (PRColor){ .957f, .925f, .847f, 1 };
        dark = false;
    }
    p_pr_page_set_style(ui, size, .4f, 660, dark, text, accent, bg);
}

/// The word at UTF-16 offset `at` or after it, and its sentence, as Swift sends them.
static NSUInteger word(PRUi *ui, NSUInteger at) {
    NSUInteger n = book.length;
    NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    while (at > 0 && ![space characterIsMember:[book characterAtIndex:at - 1]]) at--;
    NSUInteger end = at;
    while (end < n && ![space characterIsMember:[book characterAtIndex:end]]) end++;
    NSUInteger s = at, e = end;
    while (s > 0 && [book characterAtIndex:s - 1] != '.' && [book characterAtIndex:s - 1] != '\n') s--;
    while (e < n && [book characterAtIndex:e - 1] != '.' && [book characterAtIndex:e] != '\n') e++;
    p_pr_page_set_word(ui, (int64_t)at, (int64_t)(end - at), (int64_t)s, (int64_t)e);
    return end + 1;
}

typedef struct { PRUi *ui; TapLayer *layer; } Win;
static Win open_window(const char *scene, float w, float h, bool dark, bool tap) {
    Win win = { .layer = [TapLayer new] };
    win.layer.tap = tap;
    win.layer.contentsScale = 2;
    win.layer.opaque = YES;
    win.layer.frame = CGRectMake(0, 0, w, h);
    win.ui = p_pr_ui_create((__bridge void *)win.layer, w, h, 2, dark, NULL, on_wake, on_event);
    if (!win.ui) { fprintf(stderr, "pr_ui_create failed\n"); exit(2); }
    p_pr_ui_set_appearance(win.ui, dark, false, false);
    p_pr_ui_set_title_bar(win.ui, 52, 78);
    style(win.ui, dark, 19);
    const char *serif = "/System/Library/Fonts/NewYork.ttf", *italic = "/System/Library/Fonts/NewYorkItalic.ttf";
    if (!p_pr_page_set_fonts(win.ui, serif, ".New York", italic, italic)) fprintf(stderr, "no New York\n");
    state(win.ui, scene);
    NSData *text = [book dataUsingEncoding:NSUTF8StringEncoding];
    p_pr_page_set_text(win.ui, text.bytes, text.length);
    NSString *name = getenv("BOOK") ? @(getenv("BOOK")) : @"book.txt";
    NSData *parts = file([name.stringByDeletingPathExtension stringByAppendingString:@"-structure.json"]);
    if (parts) p_pr_page_set_structure(win.ui, parts.bytes, parts.length);
    word(win.ui, getenv("AT") ? (NSUInteger)atoi(getenv("AT")) : MIN(40000, book.length - 1));
    return win;
}
/// Frames for `secs`, as a 60 Hz display link would call them.
static uint32_t run(PRUi *ui, double secs) {
    uint32_t flags = 0;
    for (int i = 0, n = (int)ceil(secs * 60); i < n; i++) {
        @autoreleasepool { double wake; flags = p_pr_ui_frame(ui, &wake); }
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1 / 60.0]];
    }
    return flags;
}

// MARK: Checks

static int bad, good;
static void expect(bool ok, NSString *what) {
    if (ok) good++; else { bad++; printf("  FAIL %s\n", what.UTF8String); }
}
static void drain(PRUi *ui) { run(ui, .05); event_n = 0; }
static bool rect(PRUi *ui, const char *key, PRRect *r) { return p_pr_ui_rect(ui, key, r); }
static void click_at(PRUi *ui, float x, float y, uint32_t button) {
    event_n = 0;
    p_pr_ui_pointer_move(ui, x, y);
    run(ui, .03);
    p_pr_ui_pointer_down(ui, x, y, button);
    p_pr_ui_pointer_up(ui, x, y, button);
    run(ui, .05);
}
static bool click(PRUi *ui, const char *key) {
    PRRect r;
    event_n = 0;
    if (!rect(ui, key, &r)) { printf("  not drawn: %s\n", key); return false; }
    click_at(ui, r.x + r.width / 2, r.y + r.height / 2, 0);
    return true;
}
static NSString *said(void) {
    NSMutableString *s = [NSMutableString new];
    for (int i = 0; i < event_n; i++) [s appendFormat:@"[%u %lld %lld%s%s]", events[i].kind, events[i].a, events[i].b, events[i].has_text ? " " : "", events[i].text];
    return s;
}
static void expect_event(NSString *what, uint32_t kind, int64_t a, const char *text) {
    bool ok = event_n == 1 && events[0].kind == kind && events[0].a == a && events[0].has_text == (text != NULL) && (!text || !strcmp(text, events[0].text));
    expect(ok, [NSString stringWithFormat:@"%@: got %@", what, said()]);
}
static void expect_click(PRUi *ui, const char *key, uint32_t kind, int64_t a, const char *text) {
    if (!click(ui, key)) { expect(false, @(key)); return; }
    expect_event(@(key), kind, a, text);
}
static int64_t point(float x, float y) { return ((int64_t)(int32_t)roundf(x) << 32) | (uint32_t)(int32_t)roundf(y); }

static void check_controls(void) {
    PRUi *ui = open_window("reading", 1400, 800, false, false).ui;
    run(ui, .3);
    drain(ui);
    expect_click(ui, "play", PR_EVENT_TOGGLE_PLAY, 0, NULL);
    expect_click(ui, "back", PR_EVENT_BACK, 0, NULL);
    expect_click(ui, "forward", PR_EVENT_FORWARD, 0, NULL);
    expect_click(ui, "voice", PR_EVENT_VOICE, 0, NULL);
    expect_click(ui, "paste", PR_EVENT_PASTE, 0, NULL);
    expect_click(ui, "open", PR_EVENT_OPEN_FILE, 0, NULL);
    expect_click(ui, "row-B", PR_EVENT_SELECT, 0, "B");
    expect_click(ui, "contents", PR_EVENT_CONTENTS, 0, NULL);
    expect_click(ui, "page-label", PR_EVENT_CONTENTS, 0, NULL);
    expect_click(ui, "home", PR_EVENT_HOME, 0, NULL);
    expect_click(ui, "speed", PR_EVENT_PANEL, 3, NULL);
    expect_click(ui, "panel", PR_EVENT_PANEL, 0, NULL);
    const char *right[] = { "row-C", "back", "forward" };
    uint32_t rkinds[] = { PR_MENU_ROW, PR_MENU_BACK, PR_MENU_FORWARD };
    for (int i = 0; i < 3; i++) {
        PRRect r = { 0 };
        rect(ui, right[i], &r);
        click_at(ui, r.x + 5, r.y + 5, 1);
        expect_event([NSString stringWithFormat:@"right click %s", right[i]], PR_EVENT_MENU, rkinds[i], i ? NULL : "C");
        expect(event_n && events[0].b == point(r.x + 5, r.y + 5), @"the menu opens at the pointer");
    }
    // Scrubber: down, drag, release.
    PRRect r = { 0 };
    rect(ui, "scrubber", &r);
    drain(ui);
    float y = r.y + r.height / 2;
    p_pr_ui_pointer_move(ui, r.x + r.width * .25f, y);
    p_pr_ui_pointer_down(ui, r.x + r.width * .25f, y, 0);
    p_pr_ui_pointer_move(ui, r.x + r.width * .5f, y);
    run(ui, .03);
    p_pr_ui_pointer_up(ui, r.x + r.width * .5f, y, 0);
    run(ui, .03);
    Ev last = events[event_n ? event_n - 1 : 0];
    bool only = event_n >= 2;
    for (int i = 0; i < event_n; i++) only = only && events[i].kind == PR_EVENT_SCRUB && events[i].b == (i == event_n - 1);
    expect(only && llabs(last.a - 500000) <= 2000, [@"scrub: " stringByAppendingString:said()]);
    // Leaving the view mid-drag counts as the release; the rest of the drag says nothing.
    drain(ui);
    p_pr_ui_pointer_move(ui, r.x + r.width * .25f, y);
    p_pr_ui_pointer_down(ui, r.x + r.width * .25f, y, 0);
    run(ui, .03);
    event_n = 0;
    p_pr_ui_pointer_leave(ui);
    expect(event_n == 1 && events[0].kind == PR_EVENT_SCRUB && events[0].b == 1, [@"leave mid-scrub: " stringByAppendingString:said()]);
    event_n = 0;
    p_pr_ui_pointer_up(ui, r.x + r.width * .3f, y, 0);
    run(ui, .03);
    expect(event_n == 0, [@"the release of an ended scrub: " stringByAppendingString:said()]);
    // The layout rules of the bar at three widths.
    float sizes[3][2] = { { 720, 480 }, { 900, 600 }, { 1400, 800 } };
    for (int i = 0; i < 3; i++) {
        p_pr_ui_resize(ui, sizes[i][0], sizes[i][1], 2);
        run(ui, .05);
        // Two rows, each from left to right.
        const char *keys[] = { "page-label", "speed", "time-left", "voice", "back", "play", "forward", "panel" };
        float side = sizes[i][0] < 860 ? 220 : 260, edge = side;
        for (int k = 0; k < 8; k++) {
            if (k == 3) edge = side;
            bool drawn = rect(ui, keys[k], &r);
            expect(drawn && r.x >= edge - .5f && r.x + r.width <= sizes[i][0] + .5f, [NSString stringWithFormat:@"%s stays in place at %.0f (%.1f after %.1f)", keys[k], sizes[i][0], r.x, edge]);
            edge = r.x + r.width;
        }
    }
    p_pr_ui_destroy(ui);
}

static void check_page(void) {
    PRUi *ui = open_window("reading", 1100, 700, false, false).ui;
    run(ui, .4);
    drain(ui);
    // A click on the reading line lands in the word's paragraph, and on a real character.
    float line = 52 + roundf((700 - 52) * .42f);
    click_at(ui, 260 + 420, line, 0);
    int64_t at = event_n == 1 ? events[0].a : -1;
    NSRange para = [book paragraphRangeForRange:NSMakeRange(40000, 0)];
    expect(event_n == 1 && events[0].kind == PR_EVENT_WORD_CLICKED && NSLocationInRange((NSUInteger)at, para), [NSString stringWithFormat:@"a word click: %@ in %@", said(), NSStringFromRange(para)]);
    printf("  word click at (680, %.0f): offset %lld, “%s”\n", line, at, at >= 0 ? [book substringWithRange:NSMakeRange((NSUInteger)at, MIN(18, book.length - (NSUInteger)at))].UTF8String : "");
    // A press that moves is no click; the header, the sidebar and the bar are not the page.
    event_n = 0;
    p_pr_ui_pointer_down(ui, 600, 300, 0);
    p_pr_ui_pointer_move(ui, 640, 300);
    p_pr_ui_pointer_up(ui, 640, 300, 0);
    run(ui, .05);
    expect(event_n == 0, [@"a drag on the page: " stringByAppendingString:said()]);
    click_at(ui, 700, 20, 0);
    expect(event_n == 0, [@"a click on the header's title: " stringByAppendingString:said()]);
    click_at(ui, 290, 690, 0);
    expect(event_n == 0, [@"a click on the bar: " stringByAppendingString:said()]);
    // A hand scroll is told once; momentum is not a hand.
    drain(ui);
    p_pr_ui_scroll(ui, 600, 300, 0, -20, true, PR_PHASE_NONE, PR_PHASE_CHANGED, 0);
    expect(event_n == 0, @"momentum alone keeps following");
    p_pr_ui_scroll(ui, 600, 300, 0, -20, true, PR_PHASE_CHANGED, PR_PHASE_NONE, 0);
    p_pr_ui_scroll(ui, 600, 300, 0, -20, true, PR_PHASE_CHANGED, PR_PHASE_NONE, 0);
    expect_event(@"a hand scroll", PR_EVENT_SCROLLED, 0, NULL);
    // It scrolled: another word is on the reading line.
    for (int i = 0; i < 20; i++) p_pr_ui_scroll(ui, 600, 300, 0, -40, true, PR_PHASE_CHANGED, PR_PHASE_NONE, 0);
    run(ui, .1);
    click_at(ui, 680, line, 0);
    int64_t far = event_n == 1 ? events[0].a : -1;
    expect(far > at + 500, [NSString stringWithFormat:@"the page moved: %lld after %lld", far, at]);
    // Swift's answer, then "Back to the Word": the word glides back.
    state(ui, "scrolled");
    run(ui, .1);
    expect_click(ui, "back-to-word", PR_EVENT_BACK_TO_WORD, 0, NULL);
    state(ui, "reading");
    run(ui, .8);
    click_at(ui, 680, line, 0);
    expect(event_n == 1 && events[0].a == at, [NSString stringWithFormat:@"back to the word: %@, was %lld", said(), at]);
    // Following: a word three paragraphs on glides to the line.
    NSUInteger next = 40000;
    for (int i = 0; i < 3; i++) next = NSMaxRange([book paragraphRangeForRange:NSMakeRange(next, 0)]);
    word(ui, next + 5);
    run(ui, .8);
    click_at(ui, 300 + 70, line, 0);
    expect(event_n == 1 && NSLocationInRange((NSUInteger)events[0].a, [book paragraphRangeForRange:NSMakeRange(next, 0)]), [@"the page follows: " stringByAppendingString:said()]);
    // Pulled past its start the page stretches, holds, and springs back when the fingers lift.
    word(ui, 0);
    run(ui, .8);
    p_pr_ui_scroll(ui, 600, 300, 0, 30, true, PR_PHASE_BEGAN, PR_PHASE_NONE, 0);
    for (int i = 0; i < 6; i++) p_pr_ui_scroll(ui, 600, 300, 0, 60, true, PR_PHASE_CHANGED, PR_PHASE_NONE, 0);
    run(ui, .3);
    double wake;
    expect(!(p_pr_ui_frame(ui, &wake) & PR_FRAME_ANIMATING), @"a stretched page holds still under the fingers");
    p_pr_ui_scroll(ui, 600, 300, 0, 0, true, PR_PHASE_ENDED, PR_PHASE_NONE, 0);
    expect(p_pr_ui_frame(ui, &wake) & PR_FRAME_ANIMATING, @"it springs back when they lift");
    run(ui, 1.5);
    expect(!(p_pr_ui_frame(ui, &wake) & PR_FRAME_ANIMATING), @"and comes to rest");
    // A state that does not parse is ignored.
    p_pr_ui_set_state(ui, (const uint8_t *)"{\"items\": 3}", 12);
    run(ui, .05);
    PRRect r;
    expect(rect(ui, "row-A", &r), @"a bad state changes nothing");
    p_pr_ui_destroy(ui);
}

/// The reading panel: its menu, a section, and what closes it.
static void check_panel(void) {
    PRUi *ui = open_window("panel", 1100, 700, false, false).ui;
    PRRect r = { 0 };
    run(ui, .5);
    drain(ui);
    expect(!rect(ui, "play", &r), @"the panel takes the bar's place");
    for (int i = 0; i < 4; i++) expect_click(ui, [NSString stringWithFormat:@"panel-entry-%d", i].UTF8String, PR_EVENT_PANEL, i + 1, NULL);
    expect_click(ui, "panel-theme-2", PR_EVENT_PANEL_THEME, 2, NULL);
    expect_click(ui, "panel-credits", PR_EVENT_CREDITS, 0, NULL);
    // The panel itself is no way out, and the page above it is; its words take no click.
    rect(ui, "panel-sheet", &r);
    click_at(ui, r.x + 8, r.y + r.height / 2, 0);
    expect(event_n == 0, [@"a click beside the entries: " stringByAppendingString:said()]);
    click_at(ui, 680, 200, 0);
    expect_event(@"a click above the panel", PR_EVENT_DISMISS, 0, NULL);
    state(ui, "panel-voice");
    run(ui, .5);
    expect_click(ui, "panel-back", PR_EVENT_PANEL, 0, NULL);
    expect_click(ui, "panel-tab-0", PR_EVENT_PANEL_TAB, 0, NULL);
    expect_click(ui, "panel-option-0-2", PR_EVENT_PANEL_OPTION, 0, NULL);
    expect(event_n && events[0].b == 2, @"which voice");
    expect_click(ui, "panel-status", PR_EVENT_PANEL_STATUS, 0, NULL);
    state(ui, "panel-text");
    run(ui, .5);
    expect_click(ui, "panel-option-2-1", PR_EVENT_PANEL_OPTION, 2, NULL);
    expect(event_n && events[0].b == 1, @"which line spacing");
    // In the smallest window every option is on screen, or a scroll away; the foot always is.
    p_pr_ui_resize(ui, 720, 480, 2);
    run(ui, .5);
    PRRect foot = { 0 };
    expect(rect(ui, "panel-sheet", &r) && r.y >= 52 && rect(ui, "panel-credits", &foot) && foot.y + foot.height <= 480, [NSString stringWithFormat:@"the panel fits a low window: %.1f %.1f", r.y, foot.y]);
    state(ui, "reading");
    run(ui, .1);
    expect(!rect(ui, "panel-sheet", &r) && rect(ui, "play", &r), @"closed, the bar is back");
    p_pr_ui_destroy(ui);
}

static void check_scenes(void) {
    PRUi *ui = open_window("contents", 1100, 700, false, false).ui;
    PRRect r = { 0 }, list = { 0 };
    run(ui, .3);
    drain(ui);
    expect_click(ui, "chapter-3", PR_EVENT_CHAPTER, 3, NULL);
    click_at(ui, 200, 300, 0);
    expect_event(@"a click beside the contents", PR_EVENT_DISMISS, 0, NULL);
    state(ui, "reading");
    run(ui, .05);
    state(ui, "contents-60");
    run(ui, .2);
    expect(rect(ui, "chapters", &list) && rect(ui, "chapter-50", &r) && r.y >= list.y && r.y + r.height <= list.y + list.height, @"the contents open on the current chapter");
    state(ui, "credits");
    run(ui, .1);
    expect_click(ui, "credits-done", PR_EVENT_DISMISS, 0, NULL);
    click_at(ui, 5, 5, 0);
    expect_event(@"a click beside the credits", PR_EVENT_DISMISS, 0, NULL);
    state(ui, "notice");
    run(ui, .1);
    expect_click(ui, "notice", PR_EVENT_DISMISS_NOTICE, 0, NULL);
    state(ui, "word");
    run(ui, .1);
    expect_click(ui, "word", PR_EVENT_TOGGLE_PLAY, 0, NULL);
    state(ui, "cover-paused");
    run(ui, .5);
    expect_click(ui, "cover", PR_EVENT_TOGGLE_PLAY, 0, NULL);
    state(ui, "empty");
    run(ui, .1);
    expect_click(ui, "empty-paste", PR_EVENT_PASTE, 0, NULL);
    expect_click(ui, "empty-open", PR_EVENT_OPEN_FILE, 0, NULL);
    p_pr_ui_resize(ui, 1400, 800, 2);
    state(ui, "home");
    run(ui, .3);
    expect_click(ui, "continue-play", PR_EVENT_PLAY_ITEM, 0, "A");
    expect_click(ui, "continue-book", PR_EVENT_SELECT, 0, "A");
    expect_click(ui, "tile-D", PR_EVENT_SELECT, 0, "D");
    rect(ui, "tile-C", &r);
    click_at(ui, r.x + 5, r.y + 5, 1);
    expect_event(@"right click on a book", PR_EVENT_MENU, PR_MENU_ROW, "C");
    expect_click(ui, "section-articles", PR_EVENT_SECTION, 1, NULL);
    expect_click(ui, "section-stats", PR_EVENT_SECTION, 2, NULL);
    state(ui, "home-queue");
    run(ui, .1);
    expect_click(ui, "queue-line", PR_EVENT_SECTION, 1, NULL);
    state(ui, "articles");
    run(ui, .3);
    expect_click(ui, "section-books", PR_EVENT_SECTION, 0, NULL);
    expect_click(ui, "filter-2", PR_EVENT_FILTER, 2, NULL);
    expect_click(ui, "retry-Q2", PR_EVENT_ARTICLE_RETRY, 0, "Q2");
    expect_click(ui, "remove-Q2", PR_EVENT_ARTICLE_REMOVE, 0, "Q2");
    expect(!rect(ui, "retry-Q1", &r), @"an article on its way has no Retry");
    expect_click(ui, "tile-P3", PR_EVENT_SELECT, 0, "P3");
    p_pr_ui_resize(ui, 1400, 1400, 2);
    state(ui, "stats");
    run(ui, .1);
    if (rect(ui, "heatmap", &r)) {
        click_at(ui, r.x + r.width * 2.5f / 26, r.y + r.height * 3.5f / 7, 0);
        expect_event(@"a day of the heatmap", PR_EVENT_STATS_DAY, 17, NULL);
    } else expect(false, @"the heatmap is drawn");
    expect_click(ui, "period-1", PR_EVENT_STATS_PERIOD, 1, NULL);
    expect_click(ui, "stats-earlier", PR_EVENT_STATS_STEP, -1, NULL);
    click(ui, "stats-later");
    expect(event_n == 0, [@"no later than now: " stringByAppendingString:said()]);
    expect_click(ui, "bar-3", PR_EVENT_STATS_BAR, 3, NULL);
    p_pr_ui_resize(ui, 1400, 800, 2);
    state(ui, "home");
    run(ui, .1);
    expect_click(ui, "home", PR_EVENT_HOME, 0, NULL);
    // The sidebar: its button makes the next change slide; any other change lands at once.
    state(ui, "reading");
    run(ui, .1);
    expect_click(ui, "sidebar-toggle", PR_EVENT_TOGGLE_SIDEBAR, 0, NULL);
    state(ui, "nosidebar");
    run(ui, .05);
    expect(rect(ui, "detail", &r) && r.x > 0 && r.x < 260, [NSString stringWithFormat:@"the sidebar slides: %.1f", r.x]);
    run(ui, .3);
    expect(rect(ui, "detail", &r) && r.x == 0 && r.width == 1400, [NSString stringWithFormat:@"the reader takes the whole width: %.1f %.1f", r.x, r.width]);
    expect(rect(ui, "sidebar-toggle", &r) && r.x >= 78 && r.x + r.width < 130 && fabsf(r.y + r.height / 2 - 26) < .6f, [NSString stringWithFormat:@"the toggle beside the traffic lights: %.1f %.1f", r.x, r.y]);
    state(ui, "reading");
    run(ui, .02);
    expect(rect(ui, "detail", &r) && r.x == 260, [NSString stringWithFormat:@"at once: %.1f", r.x]);
    p_pr_ui_destroy(ui);
}

/// The parts of a structured text: pictures, notes, a picture still to be made and one that is gone.
static void check_parts(void) {
    setenv("BOOK", "parts.txt", 1);
    setenv("AT", "0", 1);
    book = [[NSString alloc] initWithData:file(@"parts.txt") encoding:NSUTF8StringEncoding];
    event_n = 0;
    PRUi *ui = open_window("reading", 1100, 3200, false, false).ui;
    run(ui, .6);
    int shown = 0, failed = 0;
    for (int i = 0; i < event_n; i++) {
        shown += events[i].kind == PR_EVENT_FIGURE_SHOWN && events[i].a == 3;
        failed += events[i].kind == PR_EVENT_FIGURE_FAILED && events[i].a == 2;
    }
    expect(shown == 1 && failed == 1 && event_n == 2, [@"a picture to make and one that is gone are told once: " stringByAppendingString:said()]);
    p_pr_page_figure(ui, 3, [fixtures stringByAppendingPathComponent:@"photo.png"].UTF8String);
    p_pr_page_figure(ui, 99, NULL);
    run(ui, .3);
    // Look down the column for every kind of target.
    int notes = 0, figures = 0, words = 0;
    for (float y = 60; y < 3000; y += 6) for (float x = 360; x < 1040; x += 12) {
        event_n = 0;
        p_pr_ui_pointer_down(ui, x, y, 0);
        p_pr_ui_pointer_up(ui, x, y, 0);
        p_pr_ui_frame(ui, NULL);
        for (int i = 0; i < event_n; i++) {
            if (events[i].kind == PR_EVENT_NOTE) { notes |= 1 << events[i].a; expect(events[i].b == point(x, y), @"a note says where"); }
            if (events[i].kind == PR_EVENT_FIGURE) figures |= 1 << events[i].a;
            if (events[i].kind == PR_EVENT_WORD_CLICKED) {
                words++;
                if (events[i].a < 0 || events[i].a >= (int64_t)book.length) expect(false, @"a word click inside the text");
            }
        }
    }
    expect(notes == 3, [NSString stringWithFormat:@"both notes take a click: %d", notes]);
    expect(figures == 15, [NSString stringWithFormat:@"every picture takes a click: %d", figures]);
    expect(words > 500, [NSString stringWithFormat:@"the words still do: %d", words]);
    // Another typeface, and none: the system's.
    expect(p_pr_page_set_fonts(ui, "Georgia", "Georgia-Bold", "Georgia-Italic", "Georgia-BoldItalic"), @"Georgia");
    run(ui, .1);
    expect(!p_pr_page_set_fonts(ui, "NoSuchFont-Regular", NULL, NULL, NULL), @"a font that is not there");
    expect(p_pr_page_set_fonts(ui, NULL, NULL, NULL, NULL), @"the system's sans");
    run(ui, .1);
    state(ui, "missing-images");
    run(ui, .1);
    expect_click(ui, "retry-images", PR_EVENT_RETRY_IMAGES, 0, NULL);
    state(ui, "fetching-images");
    run(ui, .1);
    click(ui, "retry-images");
    expect(event_n == 0, [@"not while they are fetched: " stringByAppendingString:said()]);
    p_pr_ui_destroy(ui);
}

/// Focus while listening. What shows is told by what takes a click, and by the frames asked for.
static void check_focus(void) {
    PRUi *ui = open_window("playing", 1100, 700, false, false).ui;
    PRRect play = { 0 };
    p_pr_ui_pointer_move(ui, 600, 300);
    run(ui, 1.0);
    expect(rect(ui, "play", &play), @"the bar shows");
    float x = play.x + play.width / 2, y = play.y + play.height / 2;
    double wake = -1;
    uint32_t flags = p_pr_ui_frame(ui, &wake);
    expect(wake > 0 && wake < 1.2 && !(flags & PR_FRAME_ANIMATING), [NSString stringWithFormat:@"the timer asks for a frame: %.2f, flags %u", wake, flags]);
    run(ui, 1.7);
    flags = p_pr_ui_frame(ui, &wake);
    expect(!(flags & PR_FRAME_ANIMATING) && wake < 0, [NSString stringWithFormat:@"then the window rests: %.2f, flags %u", wake, flags]);
    // Hidden, the bar takes no click (the pointer has not moved, so it stays hidden): the page does.
    event_n = 0;
    p_pr_ui_pointer_down(ui, x, y, 0);
    p_pr_ui_pointer_up(ui, x, y, 0);
    run(ui, .05);
    expect(event_n == 1 && events[0].kind == PR_EVENT_WORD_CLICKED, [@"a click where the bar was: " stringByAppendingString:said()]);
    p_pr_ui_show_chrome(ui);
    run(ui, .02);
    event_n = 0;
    p_pr_ui_pointer_down(ui, x, y, 0);
    p_pr_ui_pointer_up(ui, x, y, 0);
    run(ui, .05);
    expect_event(@"a key brings the bar back at once", PR_EVENT_TOGGLE_PLAY, 0, NULL);
    // The bottom band and a held window keep it.
    p_pr_ui_pointer_move(ui, x, y);
    run(ui, 2.6);
    event_n = 0;
    p_pr_ui_pointer_down(ui, x, y, 0);
    p_pr_ui_pointer_up(ui, x, y, 0);
    run(ui, .05);
    expect_event(@"the pointer over the bar keeps it", PR_EVENT_TOGGLE_PLAY, 0, NULL);
    p_pr_ui_pointer_move(ui, 600, 300);
    state(ui, "held");
    run(ui, 2.6);
    event_n = 0;
    p_pr_ui_pointer_down(ui, x, y, 0);
    p_pr_ui_pointer_up(ui, x, y, 0);
    run(ui, .05);
    expect_event(@"chromeHeld keeps it", PR_EVENT_TOGGLE_PLAY, 0, NULL);
    p_pr_ui_destroy(ui);
}

static PRUi *nested;
static int nested_n;
static void destroy_inside(void *ctx, uint32_t kind, int64_t a, int64_t b, const char *text) {
    nested_n++;
    state(nested, "reading");
    PRRect r;
    rect(nested, "play", &r);
    p_pr_ui_destroy(nested);
}
/// The handler may call in again, and may even destroy the view.
static void check_reentry(void) {
    TapLayer *layer = [TapLayer new];
    layer.contentsScale = 2;
    nested = p_pr_ui_create((__bridge void *)layer, 1100, 700, 2, false, NULL, on_wake, destroy_inside);
    p_pr_ui_set_title_bar(nested, 52, 78);
    state(nested, "reading");
    run(nested, .1);
    PRRect r;
    expect(rect(nested, "play", &r), @"play is drawn");
    p_pr_ui_pointer_move(nested, r.x + 10, r.y + 10);
    p_pr_ui_pointer_down(nested, r.x + 10, r.y + 10, 0);
    p_pr_ui_pointer_up(nested, r.x + 10, r.y + 10, 0);
    if (!nested_n) p_pr_ui_frame(nested, NULL);
    expect(nested_n == 1, [NSString stringWithFormat:@"a handler that calls in and destroys the view: %d", nested_n]);
}

// MARK: Bench

static double now_ms(clockid_t c) { return clock_gettime_nsec_np(c) / 1e6; }
static int by_value(const void *a, const void *b) { double d = *(const double *)a - *(const double *)b; return d < 0 ? -1 : d > 0; }
/// Prints: name, frames, main-thread CPU ms (median, p95, p99, mean), frames drawn,
/// CPU ms per frame over all threads.
static void report(const char *name, double *cpu, int n, int drew, double all) {
    qsort(cpu, (size_t)n, sizeof *cpu, by_value);
    double sum = 0;
    for (int i = 0; i < n; i++) sum += cpu[i];
    printf("%s\t%d\t%.4f\t%.4f\t%.4f\t%.4f\t%d\t%.4f\n", name, n, cpu[n / 2], cpu[(int)(n * .95)], cpu[(int)(n * .99)], sum / n, drew, all / n);
}
static double footprint_mb(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &n);
    return info.phys_footprint / 1048576.0;
}
typedef void (^Step)(int i);
/// `n` ticks 8 ms apart. As in the app (CanvasView.swift), a tick asks for a frame only after `prep`
/// did something or while the library says it animates; other ticks count as zero.
static void ticks(PRUi *ui, const char *name, int n, bool (^prep)(int i)) {
    double cpu[n], all = now_ms(CLOCK_PROCESS_CPUTIME_ID);
    int drew = 0;
    bool wants = false;
    for (int i = 0; i < n; i++) @autoreleasepool {
        double t = now_ms(CLOCK_THREAD_CPUTIME_ID), wake;
        wants |= prep(i);
        if (wants) {
            uint32_t flags = p_pr_ui_frame(ui, &wake);
            wants = flags & PR_FRAME_ANIMATING;
            if (flags & PR_FRAME_DREW) drew++;
        }
        cpu[i] = now_ms(CLOCK_THREAD_CPUTIME_ID) - t;
        [CATransaction flush];
        usleep(8000);
    }
    report(name, cpu, n, drew, now_ms(CLOCK_PROCESS_CPUTIME_ID) - all);
}
/// `n` frames 8 ms apart, `prep` before each: the CPU of prep and frame together.
static void series(PRUi *ui, const char *name, int n, Step prep) {
    double cpu[n], all = now_ms(CLOCK_PROCESS_CPUTIME_ID);
    int drew = 0;
    for (int i = 0; i < n; i++) @autoreleasepool {
        double t = now_ms(CLOCK_THREAD_CPUTIME_ID), wake;
        if (prep) prep(i);
        if (p_pr_ui_frame(ui, &wake) & PR_FRAME_DREW) drew++;
        cpu[i] = now_ms(CLOCK_THREAD_CPUTIME_ID) - t;
        [CATransaction flush];
        usleep(8000);
    }
    report(name, cpu, n, drew, now_ms(CLOCK_PROCESS_CPUTIME_ID) - all);
}
static void bench(void) {
    double base = footprint_mb();
    double w0 = now_ms(CLOCK_UPTIME_RAW), c0 = now_ms(CLOCK_PROCESS_CPUTIME_ID), wake;
    PRUi *ui = open_window("reading", 1100, 700, false, false).ui;
    p_pr_ui_frame(ui, &wake);
    printf("first-frame-wall\t1\t%.2f\nfirst-frame-cpu\t1\t%.2f\n", now_ms(CLOCK_UPTIME_RAW) - w0, now_ms(CLOCK_PROCESS_CPUTIME_ID) - c0);
    run(ui, .8);
    printf("memory-open\t1\t%.1f\n", footprint_mb() - base);
    __block NSUInteger at = 40000;
    // Reading aloud: three to four words a second. The number that matters most: it goes on for hours.
    ticks(ui, "listen", 720, ^bool(int i) { if (i % 36) return false; at = word(ui, at); return true; });
    // A word each frame: every one changes the ink of the whole page.
    series(ui, "word-each-frame", 240, ^(int i) { at = word(ui, at); });
    NSData *a = file(@"reading.json"), *b = file(@"scrolled.json");
    series(ui, "state-change", 160, ^(int i) { NSData *d = i & 1 ? a : b; p_pr_ui_set_state(ui, d.bytes, d.length); });
    series(ui, "hover", 160, ^(int i) { p_pr_ui_pointer_move(ui, 20 + (i * 37) % 1000, 20 + (i * 23) % 660); });
    series(ui, "scroll", 480, ^(int i) { p_pr_ui_scroll(ui, 600, 300, 0, -24, true, PR_PHASE_CHANGED, PR_PHASE_NONE, 0); });
    series(ui, "scroll-fast", 160, ^(int i) { p_pr_ui_scroll(ui, 600, 300, 0, -900, true, PR_PHASE_CHANGED, PR_PHASE_NONE, 0); });
    state(ui, "reading");
    series(ui, "jump", 40, ^(int i) { at = 60000 + (NSUInteger)i * 25000; word(ui, at); });
    NSData *lib = file(@"library-200.json");
    series(ui, "library-200", 40, ^(int i) { p_pr_ui_set_state(ui, lib.bytes, lib.length); });
    p_pr_ui_set_state(ui, a.bytes, a.length);
    NSData *text = [book dataUsingEncoding:NSUTF8StringEncoding];
    series(ui, "set-text", 12, ^(int i) { p_pr_page_set_text(ui, text.bytes, text.length); });
    series(ui, "resize", 60, ^(int i) { p_pr_ui_resize(ui, 1100 - i * 4, 700, 2); });
    run(ui, .3);
    printf("memory-after\t1\t%.1f\n", footprint_mb() - base);
    p_pr_ui_destroy(ui);
}

static int refused;
static id refuse(id self, SEL cmd, dispatch_data_t data, NSError **error) { refused++; return nil; }

int main(int argc, char **argv) {
    @autoreleasepool {
        if (getenv("NO_METALLIB")) {
            Class c = object_getClass(MTLCreateSystemDefaultDevice());
            class_replaceMethod(c, @selector(newLibraryWithData:error:), (IMP)refuse, "@@:@^@");
        }
        if (argc < 4) { fprintf(stderr, "drive LIB FIXTURES snap|check|bench ...\n"); return 2; }
        [NSApplication sharedApplication].activationPolicy = NSApplicationActivationPolicyProhibited;
        void *lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
        if (!lib) { fprintf(stderr, "%s\n", dlerror()); return 2; }
#define LOAD(f) if (!(p_##f = dlsym(lib, #f))) { fprintf(stderr, "missing %s\n", #f); return 2; }
        FNS(LOAD)
        fixtures = @(argv[2]);
        book = [[NSString alloc] initWithData:file(getenv("BOOK") ? @(getenv("BOOK")) : @"book.txt") encoding:NSUTF8StringEncoding];
        if (!strcmp(argv[3], "snap") && argc == 8) {
            float w = 900, h = 600;
            sscanf(argv[6], "%fx%f", &w, &h);
            Win win = open_window(argv[5], w, h, !strcmp(argv[7], "dark"), true);
            run(win.ui, getenv("WAIT") ? atof(getenv("WAIT")) : 1.0);
            bool ok = save(win.layer, @(argv[4]));
            if (getenv("NO_METALLIB")) printf("prebuilt shaders refused: %d\n", refused);
            p_pr_ui_destroy(win.ui);
            return ok ? 0 : 1;
        }
        if (!strcmp(argv[3], "check")) {
            const char *part = argc > 4 ? argv[4] : "";
            if (!*part || !strcmp(part, "controls")) check_controls();
            if (!*part || !strcmp(part, "page")) check_page();
            if (!*part || !strcmp(part, "scenes")) check_scenes();
            if (!*part || !strcmp(part, "panel")) check_panel();
            if (!*part || !strcmp(part, "focus")) check_focus();
            if (!*part || !strcmp(part, "reentry")) check_reentry();
            if (!*part || !strcmp(part, "parts")) check_parts();
            printf("%s %s: %d passed, %d failed\n", bad ? "FAIL" : "ok", part, good, bad);
            return bad != 0;
        }
        if (!strcmp(argv[3], "bench")) { bench(); return 0; }
        return 2;
    }
}
