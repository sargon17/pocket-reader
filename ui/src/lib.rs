//! Pocket Reader's Rune views behind a small C interface (`c/include/pocket_reader_ui.h`).
//!
//! The Swift side owns the window, the `CAMetalLayer`, the display link and all the app's state.
//! It feeds this library input and what to show; this library draws, and tells Swift what the user
//! did through the event callback. Every function runs on the main thread.

#![allow(unsafe_code)]

#[cfg(any(test, feature = "fixtures"))]
pub mod fixtures;
pub mod events;
pub mod glyphs;
pub mod layout;
pub mod model;
pub mod page;
pub mod window;
pub mod text;

use std::ffi::{CString, c_char, c_void};
use std::sync::Arc;
use std::time::Instant;

use rune::embed::LayerHost;
use rune::{AppSpec, Color, GesturePhase, Key, KeyEvent, Mods, WheelEvent};

use page::{Glide, Out, Page, Placement};
use text::BookText;

/// An sRGB colour with straight alpha, components 0...1.
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct PRColor {
    pub r: f32,
    pub g: f32,
    pub b: f32,
    pub a: f32,
}

impl PRColor {
    fn color(self) -> Color {
        let c = |v: f32| (v.clamp(0.0, 1.0) * 255.0).round() as u8;
        Color::srgb_u8(c(self.r), c(self.g), c(self.b)).alpha(self.a.clamp(0.0, 1.0))
    }
}

/// Called from any thread when Rune wants a frame (an image decoded, a timer, the clipboard).
pub type PRWake = extern "C" fn(ctx: *mut c_void);
/// Called on the main thread, from inside a `pr_*` call, when the user did something. See
/// `PR_EVENT_*`.
pub type PREvent = extern "C" fn(ctx: *mut c_void, kind: u32, a: i64, b: i64, text: *const c_char);

pub use events::*;

pub const PR_FRAME_DREW: u32 = 1;
pub const PR_FRAME_ANIMATING: u32 = 2;

pub const PR_MOD_SHIFT: u32 = 1;
pub const PR_MOD_CONTROL: u32 = 2;
pub const PR_MOD_OPTION: u32 = 4;
pub const PR_MOD_COMMAND: u32 = 8;

pub const PR_PHASE_NONE: u32 = 0;
pub const PR_PHASE_BEGAN: u32 = 1;
pub const PR_PHASE_CHANGED: u32 = 2;
pub const PR_PHASE_ENDED: u32 = 3;
pub const PR_PHASE_CANCELLED: u32 = 4;

pub const PR_CURSOR_ARROW: u32 = 0;
pub const PR_CURSOR_POINTER: u32 = 1;
pub const PR_CURSOR_TEXT: u32 = 2;

pub struct PRUi {
    host: LayerHost<Page>,
    ctx: *mut c_void,
    on_event: PREvent,
    events: Vec<Out>,
    press: Option<(f32, f32)>,
    /// A click on a word, sent after the next frame unless a control over the page (the capsules)
    /// took it: Rune runs `on_press` handlers then, not inside `pointer_up`.
    click: Option<i64>,
    born: Instant,
}

struct SendPtr(*mut c_void);
// SAFETY: the pointer is an opaque token Swift's wake callback looks up on its own; it is never
// dereferenced here.
unsafe impl Send for SendPtr {}
unsafe impl Sync for SendPtr {}

/// Whether the Rust library is linked (the stub, ui/c/stub.c, says no).
#[unsafe(no_mangle)]
pub extern "C" fn pr_ui_available() -> bool { true }

/// Attaches Rune to `layer` (a `CAMetalLayer *` that outlives the returned handle). `ctx` is
/// passed back to `wake` and `event` as is. Returns null when the GPU surface cannot be made.
///
/// # Safety
/// `layer` must be a valid `CAMetalLayer`; call on the main thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pr_ui_create(
    layer: *mut c_void,
    width: f32,
    height: f32,
    scale: f32,
    dark: bool,
    ctx: *mut c_void,
    wake: PRWake,
    event: PREvent,
) -> *mut PRUi {
    let token = SendPtr(ctx);
    let waker: rune::runtime::Waker = Arc::new(move || {
        let token = &token;
        wake(token.0)
    });
    let image_waker = Arc::clone(&waker);
    let spec = AppSpec::new("Pocket Reader", (width, height), Page::default, window::view);
    let mut state = Page { scale, images: rune::ImageCache::new(image_waker), ..Page::default() };
    state.set_viewport((width, height));
    // SAFETY: the caller hands a live CAMetalLayer and calls on the main thread.
    match unsafe { LayerHost::from_core_animation_layer(layer, &spec, state, (width, height), scale, dark, waker) } {
        Ok(host) => Box::into_raw(Box::new(PRUi { host, ctx, on_event: event, events: Vec::new(), press: None, click: None, born: Instant::now() })),
        Err(error) => {
            eprintln!("pocket_reader_ui: no Rune surface: {error}");
            std::ptr::null_mut()
        }
    }
}

/// # Safety
/// `ui` comes from `pr_ui_create` and is not used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pr_ui_destroy(ui: *mut PRUi) {
    if !ui.is_null() {
        // SAFETY: made by Box::into_raw in pr_ui_create.
        drop(unsafe { Box::from_raw(ui) });
    }
}

/// Runs `f` on the handle, then delivers the events it queued with no borrow held, so the Swift
/// handler may call back in.
fn with<R>(ui: *mut PRUi, f: impl FnOnce(&mut PRUi) -> R) -> Option<R> {
    if ui.is_null() { return None; }
    // SAFETY: Swift passes the handle pr_ui_create returned, on the main thread.
    let (out, events, ctx, on_event) = {
        let ui = unsafe { &mut *ui };
        let out = f(ui);
        let mut events = std::mem::take(&mut ui.events);
        events.append(&mut ui.host.runtime_mut().state.outbox);
        (out, events, ui.ctx, ui.on_event)
    };
    for (kind, a, b, text) in events {
        // An id with a NUL cannot be a C string; Swift's ids are UUIDs, so it is dropped as NULL.
        let text = text.and_then(|t| CString::new(t).ok());
        on_event(ctx, kind, a, b, text.as_ref().map_or(std::ptr::null(), |t| t.as_ptr()));
    }
    Some(out)
}

/// The view's size in points and the screen's scale.
#[unsafe(no_mangle)]
pub extern "C" fn pr_ui_resize(ui: *mut PRUi, width: f32, height: f32, scale: f32) {
    with(ui, |ui| {
        ui.host.resize((width, height), scale);
        ui.host.runtime_mut().update(|s, tx| {
            s.scale = scale;
            if s.viewport != (width, height) {
                let before = s.pane;
                s.set_viewport((width, height));
                if s.pane != before {
                    s.place = Some(Placement::Instant);
                    page::place(s, tx);
                }
            }
        });
    });
}

/// The system's look: dark, reduced motion, increased contrast.
#[unsafe(no_mangle)]
pub extern "C" fn pr_ui_set_appearance(ui: *mut PRUi, dark: bool, reduce_motion: bool, high_contrast: bool) {
    with(ui, |ui| {
        let rt = ui.host.runtime_mut();
        rt.set_system_dark(dark);
        rt.set_system_reduced_motion(reduce_motion);
        rt.update(|s, _| {
            s.reduce_motion = reduce_motion;
            s.shade.high_contrast = high_contrast;
            if reduce_motion { s.glide = None; }
        });
    });
}

/// Steps and draws one frame; call from the display link. Returns `PR_FRAME_*` flags: keep the
/// display link running while `PR_FRAME_ANIMATING` is set. `wake_after` (may be null) gets the
/// seconds until Rune wants a frame again without input, or a negative number for never.
///
/// # Safety
/// `wake_after` and `cpu_us` are null or point to a writable `f64` / `u64`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pr_ui_frame(ui: *mut PRUi, wake_after: *mut f64, cpu_us: *mut u64) -> u32 {
    with(ui, |ui| {
        let now = Instant::now();
        let rt = ui.host.runtime_mut();
        // A cover was still decoding at the last build: the image cache's waker brought us here, so
        // build the view again to show it (nothing else in the state changed).
        if rt.state.images_waiting.get() {
            rt.update(|_, _| {});
        }
        if let Some(glide) = rt.state.glide {
            let (y, landed) = glide.at(now);
            if std::env::var_os("PR_DEBUG").is_some() { eprintln!("pr: glide to {y} landed {landed}"); }
            rt.update(|s, tx| {
                tx.live_only();
                tx.scroll_to_instant(page::PAGE, 0.0, y);
                if landed { s.glide = None; }
            });
        }
        let frame = ui.host.frame();
        if let Some(offset) = ui.click.take() {
            if !std::mem::take(&mut ui.host.runtime_mut().state.swallow) {
                ui.events.push((PR_EVENT_WORD_CLICKED, offset, 0, None));
            }
        }
        if std::env::var_os("PR_DEBUG").is_some() {
            ui.host.runtime_mut().update(|_, tx| {
                tx.live_only();
                tx.read_scroll_offset(page::PAGE, |_: &mut Page, pos, _| eprintln!("pr: scroll {:?}", pos.map(|p| (p.offset[1], p.max[1]))));
            });
            eprintln!("pr: frame drew {} animating {}", frame.drew, frame.animating);
        }
        // The word's line was measured after layout: glide it to the reading line.
        let s = &mut ui.host.runtime_mut().state;
        if let Some(m) = s.measured.take() {
            if std::env::var_os("PR_DEBUG").is_some() { eprintln!("pr: measured {m:?} glide {:?} follows {}", s.glide, s.follows); }
            let from = s.glide.map_or(m.offset, |g| g.at(now).0);
            let goal = s.glide.map_or(m.offset, |g| g.to);
            if s.follows && (m.target - goal).abs() > 2.0 {
                s.glide = Some(Glide { from, to: m.target, start: now });
            }
        }
        let importing = s.model.importing;
        if importing {
            let turns = now.duration_since(ui.born).as_secs_f32() * 1.2;
            s.spin.set(turns.fract() * std::f32::consts::TAU);
        }
        let animating = frame.animating || s.glide.is_some() || s.place.is_some() || importing;
        if !wake_after.is_null() {
            // SAFETY: Swift passes a valid pointer or null.
            unsafe { *wake_after = frame.wake_after_secs.unwrap_or(-1.0) };
        }
        if !cpu_us.is_null() {
            // SAFETY: as above.
            unsafe { *cpu_us = frame.cpu_us };
        }
        (if frame.drew { PR_FRAME_DREW } else { 0 }) | (if animating { PR_FRAME_ANIMATING } else { 0 })
    })
    .unwrap_or(0)
}

/// Whether a click at (`x`, `y`) lands on the page's text: the page is the view, nothing is open
/// over it, and the point is in its pane above the control bar.
fn page_hit(s: &Page, x: f32, y: f32) -> bool {
    let Some(r) = &s.model.reader else { return false };
    if !r.loaded || r.look != model::Look::Page || r.contents.open || s.model.credits.is_some() { return false; }
    let left = s.viewport.0 - s.pane.0;
    x >= left && y >= s.header() && y < s.viewport.1 - layout::BAR_H
}

/// A scroll over the page by hand: Swift stops following the word (told once, until it answers).
fn hand_scroll(s: &mut Page, x: f32, y: f32, dx: f32, dy: f32) {
    if (dx != 0.0 || dy != 0.0) && page_hit(s, x, y) && s.model.reader.as_ref().is_some_and(|r| r.follows) && !s.scroll_told {
        s.scroll_told = true;
        s.emit(PR_EVENT_SCROLLED, 0, 0, None);
    }
}

fn mods(bits: u32) -> Mods {
    Mods {
        shift: bits & PR_MOD_SHIFT != 0,
        cmd: bits & PR_MOD_COMMAND != 0,
        alt: bits & PR_MOD_OPTION != 0,
        ctrl: bits & PR_MOD_CONTROL != 0,
        logo: bits & PR_MOD_COMMAND != 0,
    }
}

/// The pointer moved, in view points from the top left.
#[unsafe(no_mangle)]
pub extern "C" fn pr_ui_pointer_move(ui: *mut PRUi, x: f32, y: f32) {
    with(ui, |ui| {
        let rt = ui.host.runtime_mut();
        rt.state.pointer = (x, y);
        rt.pointer_move(x, y);
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn pr_ui_pointer_leave(ui: *mut PRUi) {
    with(ui, |ui| ui.host.runtime_mut().pointer_leave());
}

/// A button went down: 0 primary, 1 secondary.
#[unsafe(no_mangle)]
pub extern "C" fn pr_ui_pointer_down(ui: *mut PRUi, x: f32, y: f32, button: u32) {
    with(ui, |ui| {
        let rt = ui.host.runtime_mut();
        if button == 1 {
            rt.secondary_down(x, y);
        } else {
            rt.state.pointer = (x, y);
            rt.state.swallow = false;
            rt.pointer_down(x, y);
            ui.press = Some((x, y));
        }
    });
}

/// A button went up. A primary click (no drag) on a word of the page sends `PR_EVENT_WORD_CLICKED`.
#[unsafe(no_mangle)]
pub extern "C" fn pr_ui_pointer_up(ui: *mut PRUi, x: f32, y: f32, button: u32) {
    with(ui, |ui| {
        let rt = ui.host.runtime_mut();
        if button == 1 {
            rt.secondary_up(x, y);
            return;
        }
        rt.pointer_up(x, y);
        let swallowed = rt.state.swallow;
        let Some((px, py)) = ui.press.take() else { return };
        if swallowed || (x - px).hypot(y - py) > 4.0 || !page_hit(&rt.state, x, y) { return; }
        ui.click = page::offset_at(ui.host.runtime(), x, y).map(|offset| offset as i64);
    });
}

/// A scroll wheel or trackpad event, as `NSEvent` gives it: `dx`/`dy` in points (precise) or lines
/// (a notched wheel), positive moving the content right and down; `phase` and `momentum_phase`
/// are `PR_PHASE_*`.
#[unsafe(no_mangle)]
pub extern "C" fn pr_ui_scroll(
    ui: *mut PRUi,
    x: f32,
    y: f32,
    dx: f32,
    dy: f32,
    precise: bool,
    phase: u32,
    momentum_phase: u32,
    modifiers: u32,
) {
    with(ui, |ui| {
        let to_phase = |p: u32| match p {
            PR_PHASE_BEGAN => Some(GesturePhase::Began),
            PR_PHASE_ENDED => Some(GesturePhase::Ended),
            PR_PHASE_CANCELLED => Some(GesturePhase::Ended),
            PR_PHASE_CHANGED => Some(GesturePhase::Moved),
            _ => None,
        };
        let momentum = momentum_phase != PR_PHASE_NONE;
        let gesture = to_phase(if momentum { momentum_phase } else { phase }).unwrap_or(GesturePhase::Moved);
        let cancelled = (if momentum { momentum_phase } else { phase }) == PR_PHASE_CANCELLED;
        // A notched wheel moves 40 points a line, as Rune's own macOS windows do.
        const LINE: f32 = 40.0;
        let mut ev = if precise {
            WheelEvent::new(dx, dy).precise(true)
        } else {
            WheelEvent::new(dx * LINE, dy * LINE).notch(true).ticks(Some(dy)).ticks_x(Some(dx))
        };
        ev = ev.at(x, y).phase(gesture).cancelled(cancelled).momentum(momentum).mods(mods(modifiers));
        let rt = ui.host.runtime_mut();
        rt.state.glide = None;
        hand_scroll(&mut rt.state, x, y, dx, dy);
        rt.wheel_event(ev);
    });
}

/// A key went down or up: `keycode` is the Mac virtual key code, `chars` the characters it typed
/// (UTF-8, may be null).
///
/// # Safety
/// `chars` is null or a NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pr_ui_key(ui: *mut PRUi, down: bool, keycode: u16, chars: *const c_char, modifiers: u32) {
    // SAFETY: the caller passes null or a C string.
    let typed = if chars.is_null() { String::new() } else { unsafe { std::ffi::CStr::from_ptr(chars) }.to_string_lossy().into_owned() };
    let mods = mods(modifiers);
    let key = match keycode {
        36 | 76 => Key::Enter,
        51 => Key::Backspace,
        117 => Key::Delete,
        123 => Key::Left,
        124 => Key::Right,
        125 => Key::Down,
        126 => Key::Up,
        115 => Key::Home,
        119 => Key::End,
        116 => Key::PageUp,
        121 => Key::PageDown,
        53 => Key::Escape,
        48 => Key::Tab,
        _ if mods.cmd => match typed.chars().next() {
            Some(c) => Key::Command(c.to_ascii_lowercase()),
            None => return,
        },
        _ if !typed.is_empty() => Key::Text(typed),
        _ => return,
    };
    with(ui, |ui| {
        let ev = KeyEvent { key, mods };
        let rt = ui.host.runtime_mut();
        if down { rt.key(ev) } else { _ = rt.key_up(ev) }
    });
}

/// The cursor Rune wants under the pointer: `PR_CURSOR_*`.
#[unsafe(no_mangle)]
pub extern "C" fn pr_ui_cursor(ui: *mut PRUi) -> u32 {
    with(ui, |ui| match ui.host.runtime().cursor() {
        rune::Cursor::Pointer => PR_CURSOR_POINTER,
        rune::Cursor::Text => PR_CURSOR_TEXT,
        _ => PR_CURSOR_ARROW,
    })
    .unwrap_or(PR_CURSOR_ARROW)
}

// MARK: The page

/// The book's whole text, UTF-8, paragraphs separated by "\n". Positions everywhere else are
/// UTF-16 offsets in this text.
///
/// # Safety
/// `utf8` points to `len` bytes of UTF-8.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pr_page_set_text(ui: *mut PRUi, utf8: *const u8, len: usize) {
    // SAFETY: the caller passes `len` readable bytes.
    let bytes = if utf8.is_null() { &[][..] } else { unsafe { std::slice::from_raw_parts(utf8, len) } };
    let book = BookText::new(&String::from_utf8_lossy(bytes));
    with(ui, |ui| {
        ui.host.runtime_mut().update(move |s, tx| {
            s.book = book;
            s.generation += 1;
            s.glide = None;
            s.place = Some(Placement::Instant);
            page::place(s, tx);
        });
    });
}

/// The text size in points and the colours: the text (shaded from it), the word being read, the
/// page.
#[unsafe(no_mangle)]
pub extern "C" fn pr_page_set_style(ui: *mut PRUi, text_size: f32, text: PRColor, accent: PRColor, background: PRColor) {
    with(ui, |ui| {
        ui.host.runtime_mut().update(|s, tx| {
            let colors = page::Colors { text: text.color(), accent: accent.color(), background: background.color() };
            let resized = (s.text_size - text_size).abs() > f32::EPSILON;
            s.colors = colors;
            s.text_size = text_size;
            if resized {
                s.place = Some(Placement::Instant);
                page::place(s, tx);
            }
        });
    });
}

/// The word being read and its sentence, as UTF-16 offsets and lengths in the text. While the page
/// follows, the word's line glides to the reading line.
#[unsafe(no_mangle)]
pub extern "C" fn pr_page_set_word(ui: *mut PRUi, offset: i64, length: i64, sentence_start: i64, sentence_end: i64) {
    let clamp = |v: i64| v.max(0) as usize;
    with(ui, |ui| {
        ui.host.runtime_mut().update(|s, tx| {
            let word = (clamp(offset), clamp(length));
            let sentence = (clamp(sentence_start), clamp(sentence_end));
            if s.shade.word == word && s.shade.sentence == sentence { return tx.live_only(); }
            s.shade.word = word;
            s.shade.sentence = sentence;
            if s.place.is_none() { s.place = Some(Placement::Animated); }
            page::place(s, tx);
        });
    });
}

/// Whether the page keeps the word on the reading line. Scrolling by hand stops it (Swift says
/// so); "Back to the Word" turns it on again, and the page glides back.
#[unsafe(no_mangle)]
pub extern "C" fn pr_page_set_follows(ui: *mut PRUi, follows: bool) {
    with(ui, |ui| {
        ui.host.runtime_mut().update(|s, tx| {
            if s.follows == follows || !follows { tx.live_only(); }
            if s.follows == follows { return; }
            s.follows = follows;
            s.glide = None;
            if follows {
                s.place = Some(Placement::Animated);
                page::place(s, tx);
            }
        });
    });
}

/// The serif to set the page in, from its font file. False when it can't be read.
///
/// # Safety
/// `path` is a NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pr_page_set_font(ui: *mut PRUi, path: *const c_char) -> bool {
    if path.is_null() { return false; }
    // SAFETY: the caller passes a C string.
    let path = unsafe { std::ffi::CStr::from_ptr(path) }.to_string_lossy().into_owned();
    with(ui, |ui| {
        let mut ok = false;
        ui.host.runtime_mut().update(|s, tx| {
            ok = page::use_font(s, tx, &path);
            if ok {
                s.place = Some(Placement::Instant);
                page::place(s, tx);
            }
        });
        ok
    })
    .unwrap_or(false)
}

// MARK: The window

/// Everything the window shows except the page text and the word, as UTF-8 JSON (ui/CONTRACT.md).
/// A state that does not parse is ignored and the last good one stays.
///
/// # Safety
/// `json` points to `len` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pr_ui_set_state(ui: *mut PRUi, json: *const u8, len: usize) {
    // SAFETY: the caller passes `len` readable bytes.
    let bytes = if json.is_null() { &[][..] } else { unsafe { std::slice::from_raw_parts(json, len) } };
    let model = match model::Model::parse(bytes) {
        Ok(model) => model,
        Err(error) => return eprintln!("pocket_reader_ui: bad state: {error}"),
    };
    with(ui, |ui| {
        ui.host.runtime_mut().update(move |s, _| {
            if s.model == model { return; }
            // Swift answered the hand scroll (or the page follows again): it may be told again.
            if model.reader.as_ref().is_none_or(|r| !r.follows) { s.scroll_told = false; }
            s.model = model;
        });
    });
}

/// Where the view stays clear for the title bar's buttons: its height and the traffic lights' width.
#[unsafe(no_mangle)]
pub extern "C" fn pr_ui_set_title_bar(ui: *mut PRUi, height: f32, traffic_lights_width: f32) {
    with(ui, |ui| {
        ui.host.runtime_mut().update(|s, tx| {
            s.title_bar = (height.max(0.0), traffic_lights_width.max(0.0));
            let before = s.pane;
            s.set_viewport(s.viewport);
            if s.pane != before {
                s.place = Some(Placement::Instant);
                page::place(s, tx);
            }
        });
    });
}

#[cfg(test)]
mod tests;
