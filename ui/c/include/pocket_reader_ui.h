// Pocket Reader's drawn views (ui/src), for the Swift app.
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
/// A rectangle in view points from the top left.
typedef struct PRRect { float x, y, width, height; } PRRect;

/// Blood wants a frame. Called from any thread: hop to the main thread before touching the view.
typedef void (*PRWake)(void *ctx);
/// The user did something (PR_EVENT_*). Called on the main thread from inside a pr_* call, after
/// the library let go of the handle, so the handler may call pr_* again: those calls only queue
/// their events, and the outermost call delivers all of them in order. None comes after
/// pr_ui_destroy (also when it is called from the handler). `text` is UTF-8 or NULL and lives only
/// for the call. Don't run a modal loop (menu, panel, alert) in the handler: defer it.
typedef void (*PREvent)(void *ctx, uint32_t kind, int64_t a, int64_t b, const char *text);

/// Where a native menu opens: `b` of PR_EVENT_MENU packs the point in view points,
/// (x << 32) | (y & 0xffffffff), both rounded to whole points.
#define PR_POINT_X(b) ((int32_t)((b) >> 32))
#define PR_POINT_Y(b) ((int32_t)((b) & 0xffffffff))

// Events. Swift owns the logic: every event asks Swift to act, and Swift answers with new state.
/// A click on a word of the page: a = the UTF-16 offset of the character clicked.
#define PR_EVENT_WORD_CLICKED 1u
/// A library row was clicked: text = its id.
#define PR_EVENT_SELECT 2u
/// "Paste" (toolbar or empty state).
#define PR_EVENT_PASTE 3u
/// "Open File…" (toolbar or empty state): Swift shows the open panel.
#define PR_EVENT_OPEN_FILE 4u
/// Play or pause: the play button, or a click on the one-word or cover view.
#define PR_EVENT_TOGGLE_PLAY 5u
/// Back one sentence / forward one sentence.
#define PR_EVENT_BACK 6u
#define PR_EVENT_FORWARD 7u
/// The voice button.
#define PR_EVENT_VOICE 8u
/// The scrubber: a = the place, 0...1000000 of the text; b = 0 while dragging, 1 on release (go there).
/// The pointer leaving the view mid-drag counts as the release.
#define PR_EVENT_SCRUB 9u
/// The user scrolled the page by hand: the page stopped following the word; Swift sets
/// `reader.follows` to false.
#define PR_EVENT_SCROLLED 10u
/// "Back to the Word".
#define PR_EVENT_BACK_TO_WORD 11u
/// A control that opens a native menu was clicked: a = PR_MENU_*, b = the point (PR_POINT_X/Y), the
/// menu's top left. text = the item id for PR_MENU_ROW.
#define PR_EVENT_MENU 12u
/// The contents button or the page label: open or close the contents panel.
#define PR_EVENT_CONTENTS 13u
/// A chapter in the contents panel: a = its index in state.reader.contents.chapters.
#define PR_EVENT_CHAPTER 14u
/// The contents panel or the credits closed (click outside, Esc, "Done").
#define PR_EVENT_DISMISS 15u
/// The notice capsule was clicked.
#define PR_EVENT_DISMISS_NOTICE 16u
/// The sidebar toggle at the start of the header: Swift flips `sidebarShown` in the state. The
/// change that answers it slides (200 ms); any other change of `sidebarShown` (⌃⌘S, View menu)
/// lands at once.
#define PR_EVENT_TOGGLE_SIDEBAR 17u
/// The Library row in the sidebar: clear the selection, so the home view shows.
#define PR_EVENT_HOME 18u
/// Play on the home view's Continue card: text = the item id. Open it and play.
#define PR_EVENT_PLAY_ITEM 19u

/// A note's mark in the text: a = its index in the structure's notes, b = the point clicked.
#define PR_EVENT_NOTE 20u
/// A picture of the page: a = its index in the structure's figures. Show it large.
#define PR_EVENT_FIGURE 21u
/// A picture that is not `ready` came near the screen (once): make its file, then call pr_page_figure.
#define PR_EVENT_FIGURE_SHOWN 22u
/// A picture's file could not be read (once): a = its index.
#define PR_EVENT_FIGURE_FAILED 23u
/// The reload button in the reader's header (`reader.missingImages`): fetch the missing pictures again.
#define PR_EVENT_RETRY_IMAGES 24u
/// A section of the library: a = 0 books, 1 articles, 2 stats.
#define PR_EVENT_SECTION 25u
/// A filter of the articles: a = its index in home.filters.
#define PR_EVENT_FILTER 26u
/// Retry or remove a queued article: text = its id.
#define PR_EVENT_ARTICLE_RETRY 27u
#define PR_EVENT_ARTICLE_REMOVE 28u
/// A day of the heatmap: a = its index in stats.heat (it may be a day to come: do nothing).
#define PR_EVENT_STATS_DAY 29u
/// Week, month or year: a = the index in stats.periods. The arrows: a = -1 earlier, 1 later. A bar: a = its index.
#define PR_EVENT_STATS_PERIOD 30u
#define PR_EVENT_STATS_STEP 31u
#define PR_EVENT_STATS_BAR 32u
/// The sync button of the library's header.
#define PR_EVENT_SYNC 33u
/// The reading panel: a = 0 open it on its menu (or go back to the menu), 1 show, 2 voice, 3 speed or
/// pace, 4 text: open that section. A click on the page above it sends PR_EVENT_DISMISS.
#define PR_EVENT_PANEL 34u
/// An option: a = its group, b = its index in the group (`reader.panel.groups`).
#define PR_EVENT_PANEL_OPTION 35u
/// A tab of the voices, a colour of the page: a = its index.
#define PR_EVENT_PANEL_TAB 36u
#define PR_EVENT_PANEL_THEME 37u
/// The panel's status line while it is an action: get the chosen voice, or try again.
#define PR_EVENT_PANEL_STATUS 38u
/// "Credits" in the panel.
#define PR_EVENT_CREDITS 39u

/// PR_EVENT_MENU kinds.
/// Right click on a library row (Delete…).
#define PR_MENU_ROW 4u
/// Right click on back / forward (previous / next chapter).
#define PR_MENU_BACK 5u
#define PR_MENU_FORWARD 6u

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

/// Attaches Blood to `layer` (a CAMetalLayer that outlives the handle), `width` x `height` points at
/// `scale`. `ctx` goes back to `wake` and `event` as is. NULL when no GPU surface could be made, or
/// when the app was built without the Blood library (the stub, ui/c/stub.c).
PRUi *pr_ui_create(void *layer, float width, float height, float scale, bool dark, void *ctx, PRWake wake, PREvent event);
void pr_ui_destroy(PRUi *ui);

/// The view's size in points and the screen's scale.
void pr_ui_resize(PRUi *ui, float width, float height, float scale);
/// The colours of the window: the text (the shades are made from it), the accent, the background.
void pr_ui_set_colors(PRUi *ui, PRColor text, PRColor accent, PRColor background);
/// The system's look and accessibility settings.
void pr_ui_set_appearance(PRUi *ui, bool dark, bool reduce_motion, bool high_contrast);
/// Steps and draws one frame: call from the display link. Returns PR_FRAME_* flags; keep the
/// display link running while PR_FRAME_ANIMATING is set. `wake_after` (or NULL) gets the seconds
/// until a frame is wanted again without input (negative: none).
uint32_t pr_ui_frame(PRUi *ui, double *wake_after);

/// Also focus while listening: a moved pointer shows the reader's header and control bar again (they
/// fade out after 2 s with no pointer movement and no key while playing; ui/CONTRACT.md).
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
/// A key went down: the reader's header and control bar show at once, no fade. Call from keyDown
/// (and for a handled key equivalent) before acting on the key.
void pr_ui_show_chrome(PRUi *ui);
/// Where the control with this key was drawn in the last frame, for VoiceOver: "sidebar-toggle", "paste", "open",
/// "row-<id>", "contents", "voice", "back", "play", "forward", "speed", "panel", "retry-images", "sync",
/// "panel-back", "panel-entry-<n>", "panel-tab-<n>", "panel-option-<group>-<n>", "panel-status", "panel-theme-<n>", "panel-credits",
/// "section-books", "section-articles", "section-stats", "continue-play", "tile-<id>", "filter-<n>",
/// "retry-<id>", "remove-<id>", "period-<n>", "stats-earlier", "stats-later". False when it was not drawn.
bool pr_ui_rect(PRUi *ui, const char *key, PRRect *out);
/// The cursor Blood wants under the pointer: PR_CURSOR_*.
uint32_t pr_ui_cursor(PRUi *ui);

// MARK: The window

/// Everything the window shows except the page text and the word, as UTF-8 JSON (ui/CONTRACT.md).
/// Swift sends the whole state when something in it changes, at most once a frame.
void pr_ui_set_state(PRUi *ui, const uint8_t *json, size_t len);
/// Where the view stays clear for the window's title bar buttons (traffic lights), in points from
/// the top. Blood draws nothing that takes clicks there; the sidebar's toolbar sits to their right.
void pr_ui_set_title_bar(PRUi *ui, float height, float traffic_lights_width);

// MARK: The page

/// The page's typeface: a font file or a PostScript name for each cut, or NULL. No `regular`: the
/// system's sans. A cut that is not found is set in the nearest one. False when `regular` is not found.
bool pr_page_set_fonts(PRUi *ui, const char *regular, const char *bold, const char *italic, const char *bold_italic);
/// The book's whole text, UTF-8, paragraphs separated by "\n". Sent once per book.
void pr_page_set_text(PRUi *ui, const uint8_t *utf8, size_t len);
/// How the text sent last is set: headings, lists, quotes, code, emphasis, notes and pictures, as
/// UTF-8 JSON (ui/CONTRACT.md). Send it after pr_page_set_text; without it every paragraph is plain.
void pr_page_set_structure(PRUi *ui, const uint8_t *json, size_t len);
/// Picture `index` of the structure has its file now (`path`), or never will (NULL).
void pr_page_figure(PRUi *ui, int64_t index, const char *path);
/// The text size in points, the room between lines as a part of it, the widest the column gets, and
/// the page's own colours: whether it is a dark page, the text, the word being read, the page.
void pr_page_set_style(PRUi *ui, float text_size, float line_spacing, float column, bool dark, PRColor text, PRColor accent, PRColor background);
/// The word being read and its sentence: UTF-16 offset and length, and the sentence's start and
/// end. While the page follows, the word's line glides to the reading line (42 % from the top).
/// Whether it follows is `reader.follows` in the state: a hand scroll stops it at once (and sends
/// PR_EVENT_SCROLLED once); Swift's state turning it on again ("Back to the Word") glides back.
void pr_page_set_word(PRUi *ui, int64_t offset, int64_t length, int64_t sentence_start, int64_t sentence_end);

#endif
