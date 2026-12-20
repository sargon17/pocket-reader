// Pocket Reader's Rune views (ui/src/lib.rs), for the Swift app.
//
// Swift owns the window, the CAMetalLayer, the display link and the app's state; it feeds this
// library input and what to show, and the library draws and reports what the user did through the
// event callback. Call everything on the main thread. Coordinates are view points from the top left.
// Text positions are UTF-16 offsets in the book's text, as Swift's String.utf16 counts them.

#ifndef POCKET_READER_UI_H
#define POCKET_READER_UI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct PRUi PRUi;

/// An sRGB colour with straight alpha, components 0...1.
typedef struct PRColor { float r, g, b, a; } PRColor;

/// Rune wants a frame. Called from any thread: hop to the main thread before touching the view.
typedef void (*PRWake)(void *ctx);
/// The user did something (PR_EVENT_*). Called on the main thread from inside a pr_* call, after
/// the library let go of the handle, so the handler may call pr_* again.
typedef void (*PREvent)(void *ctx, uint32_t kind, int64_t a, int64_t b);

/// A click on a word of the page: a = the UTF-16 offset of the character clicked.
#define PR_EVENT_WORD_CLICKED 1u

/// pr_ui_frame flags.
#define PR_FRAME_DREW 1u
#define PR_FRAME_ANIMATING 2u

/// Modifier bits.
#define PR_MOD_SHIFT 1u
#define PR_MOD_CONTROL 2u
#define PR_MOD_OPTION 4u
#define PR_MOD_COMMAND 8u

/// Scroll phases, as NSEventPhase: none, began (or may begin), changed, ended, cancelled.
#define PR_PHASE_NONE 0u
#define PR_PHASE_BEGAN 1u
#define PR_PHASE_CHANGED 2u
#define PR_PHASE_ENDED 3u
#define PR_PHASE_CANCELLED 4u

/// pr_ui_cursor values.
#define PR_CURSOR_ARROW 0u
#define PR_CURSOR_POINTER 1u
#define PR_CURSOR_TEXT 2u

// MARK: The view

/// Whether the Rust library is linked (false in the stub, ui/c/stub.c).
bool pr_ui_available(void);

/// Attaches Rune to `layer` (a CAMetalLayer that outlives the handle), `width` x `height` points at
/// `scale`. `ctx` goes back to `wake` and `event` as is. NULL when no GPU surface could be made, or
/// when the app was built without the Rust library (the stub): the caller then draws natively.
PRUi *pr_ui_create(void *layer, float width, float height, float scale, bool dark, void *ctx, PRWake wake, PREvent event);
void pr_ui_destroy(PRUi *ui);

/// The view's size in points and the screen's scale.
void pr_ui_resize(PRUi *ui, float width, float height, float scale);
/// The system's look and accessibility settings.
void pr_ui_set_appearance(PRUi *ui, bool dark, bool reduce_motion, bool high_contrast);
/// Steps and draws one frame: call from the display link. Returns PR_FRAME_* flags; keep the
/// display link running while PR_FRAME_ANIMATING is set. `wake_after` (or NULL) gets the seconds
/// until a frame is wanted again without input (negative: none); `cpu_us` (or NULL) the CPU time
/// Rune spent on the frame.
uint32_t pr_ui_frame(PRUi *ui, double *wake_after, uint64_t *cpu_us);

void pr_ui_pointer_move(PRUi *ui, float x, float y);
void pr_ui_pointer_leave(PRUi *ui);
/// `button`: 0 primary, 1 secondary.
void pr_ui_pointer_down(PRUi *ui, float x, float y, uint32_t button);
void pr_ui_pointer_up(PRUi *ui, float x, float y, uint32_t button);
/// A scroll as NSEvent gives it: dx/dy in points when `precise` (trackpad), in lines otherwise
/// (a notched wheel); positive moves the content right and down. `phase` and `momentum_phase` are
/// PR_PHASE_*; `modifiers` PR_MOD_* bits.
void pr_ui_scroll(PRUi *ui, float x, float y, float dx, float dy, bool precise, uint32_t phase, uint32_t momentum_phase, uint32_t modifiers);
/// A key went down or up: the Mac virtual key code and the characters it typed (UTF-8 or NULL).
void pr_ui_key(PRUi *ui, bool down, uint16_t keycode, const char *chars, uint32_t modifiers);
/// The cursor Rune wants under the pointer: PR_CURSOR_*.
uint32_t pr_ui_cursor(PRUi *ui);

// MARK: The page

/// The serif to set the page in, from its font file (New York: CTFont's kCTFontURLAttribute).
/// Returns false when the file can't be read; the page then uses the sans font.
bool pr_page_set_font(PRUi *ui, const char *path);
/// The book's whole text, UTF-8, paragraphs separated by "\n". Sent once per book.
void pr_page_set_text(PRUi *ui, const uint8_t *utf8, size_t len);
/// The text size in points and the colours: the text (the shades are made from it), the word
/// being read, the page.
void pr_page_set_style(PRUi *ui, float text_size, PRColor text, PRColor accent, PRColor background);
/// The word being read and its sentence: UTF-16 offset and length, and the sentence's start and
/// end. While the page follows, the word's line glides to the reading line (42 % from the top).
void pr_page_set_word(PRUi *ui, int64_t offset, int64_t length, int64_t sentence_start, int64_t sentence_end);
/// Whether the page keeps the word on the reading line. Swift turns it off when the user scrolls
/// and on with "Back to the Word"; the page then glides back.
void pr_page_set_follows(PRUi *ui, bool follows);

#endif
