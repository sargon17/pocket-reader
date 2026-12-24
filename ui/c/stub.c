// Stands in for the Blood library (scripts/build-ui.sh) when it has not been built, so `swift build`
// and `swift test` link without Blood: pr_ui_create returns NULL and the library window says it can't draw.
// Package.swift defines PR_UI_LINKED when build/ui/libpocket_reader_ui.a is there.
#ifndef PR_UI_LINKED
#include "pocket_reader_ui.h"

PRUi *pr_ui_create(void *layer, float width, float height, float scale, bool dark, void *ctx, PRWake wake, PREvent event) { return NULL; }
void pr_ui_destroy(PRUi *ui) {}
void pr_ui_resize(PRUi *ui, float width, float height, float scale) {}
void pr_ui_set_appearance(PRUi *ui, bool dark, bool reduce_motion, bool high_contrast) {}
uint32_t pr_ui_frame(PRUi *ui, double *wake_after) { return 0; }
void pr_ui_pointer_move(PRUi *ui, float x, float y) {}
void pr_ui_pointer_leave(PRUi *ui) {}
void pr_ui_pointer_down(PRUi *ui, float x, float y, uint32_t button) {}
void pr_ui_pointer_up(PRUi *ui, float x, float y, uint32_t button) {}
void pr_ui_scroll(PRUi *ui, float x, float y, float dx, float dy, bool precise, uint32_t phase, uint32_t momentum_phase, uint32_t modifiers) {}
void pr_ui_key(PRUi *ui, bool down, uint16_t keycode, const char *chars, uint32_t modifiers) {}
void pr_ui_show_chrome(PRUi *ui) {}
uint32_t pr_ui_cursor(PRUi *ui) { return PR_CURSOR_ARROW; }
bool pr_ui_rect(PRUi *ui, const char *key, PRRect *out) { return false; }
bool pr_page_set_fonts(PRUi *ui, const char *regular, const char *bold, const char *italic, const char *bold_italic) { return false; }
void pr_page_set_structure(PRUi *ui, const uint8_t *json, size_t len) {}
void pr_page_figure(PRUi *ui, int64_t index, const char *path) {}
void pr_ui_set_colors(PRUi *ui, PRColor text, PRColor accent, PRColor background) {}
void pr_page_set_text(PRUi *ui, const uint8_t *utf8, size_t len) {}
void pr_page_set_style(PRUi *ui, float text_size, float line_spacing, float column, bool dark, PRColor text, PRColor accent, PRColor background) {}
void pr_page_set_word(PRUi *ui, int64_t offset, int64_t length, int64_t sentence_start, int64_t sentence_end) {}
void pr_ui_set_state(PRUi *ui, const uint8_t *json, size_t len) {}
void pr_ui_set_title_bar(PRUi *ui, float height, float traffic_lights_width) {}
#endif

