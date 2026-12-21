//! Pocket Reader's Rune views behind a small C interface (`c/include/pocket_reader_ui.h`).
//!
//! The Swift side owns the window, the `CAMetalLayer`, the display link and all the app's state.
//! It feeds this library input and what to show; this library draws, and tells Swift what the user
//! did through the event callback. Every function runs on the main thread.

#![allow(unsafe_code)]

#[cfg(any(test, feature = "fixtures"))]
pub mod fixtures;
pub mod chrome;
pub mod events;
pub mod glyphs;
pub mod layout;
pub mod model;
pub mod page;
pub mod window;
pub mod text;

use std::collections::VecDeque;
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
    /// Events waiting for Swift, in order. Only the outermost `pr_*` call hands them over.
    queue: VecDeque<Out>,
    /// Events are being handed to Swift: a `pr_*` call Swift makes from its handler only queues.
    delivering: bool,
    /// `pr_ui_destroy` came from an event handler: the handle goes when the delivery ends.
    destroyed: bool,
    press: Option<(f32, f32)>,
    /// A click on a word, sent after the next frame unless a control over the page (the capsules)
    /// took it: Rune runs `on_press` handlers then, not inside `pointer_up`.
    click: Option<i64>,
    born: Instant,
}

impl PRUi {
    /// The clock the chrome's timer and fades run on: seconds since the handle was made.
    fn now(&self) -> f64 { self.born.elapsed().as_secs_f64() }
}

struct SendPtr(*mut c_void);
// SAFETY: the pointer is an opaque token Swift's wake callback looks up on its own; it is never
// dereferenced here.
unsafe impl Send for SendPtr {}
unsafe impl Sync for SendPtr {}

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
        Ok(host) => Box::into_raw(Box::new(PRUi {
            host,
            ctx,
            on_event: event,
            queue: VecDeque::new(),
            delivering: false,
            destroyed: false,
            press: None,
            click: None,
            born: Instant::now(),
        })),
        Err(error) => {
            eprintln!("pocket_reader_ui: no Rune surface: {error}");
            std::ptr::null_mut()
        }
    }
}

/// # Safety
/// `ui` comes from `pr_ui_create` and is not used again. Called from an event handler, the handle
/// goes once the delivery in progress ends, and no event is delivered after this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pr_ui_destroy(ui: *mut PRUi) {
    if ui.is_null() { return; }
    debug_assert!(is_main_thread(), "pr_ui_destroy off the main thread");
    // SAFETY: made by Box::into_raw in pr_ui_create, not freed yet.
    let handle = unsafe { &mut *ui };
    if handle.delivering {
        handle.destroyed = true;
        handle.queue.clear();
    } else {
        // SAFETY: as above; nothing else holds it.
        drop(unsafe { Box::from_raw(ui) });
    }
}

unsafe extern "C" {
    fn pthread_main_np() -> i32;
}

fn is_main_thread() -> bool {
    // SAFETY: a plain libc query with no arguments.
    unsafe { pthread_main_np() != 0 }
}

/// Runs `f` on the handle and queues the events it raised. The outermost call then hands the queue
/// to Swift in order, with no borrow held, so the handler may call back in: those nested calls only
/// queue. Nothing is delivered once the handle is destroyed.
fn with<R>(ui: *mut PRUi, f: impl FnOnce(&mut PRUi) -> R) -> Option<R> {
    if ui.is_null() { return None; }
    debug_assert!(is_main_thread(), "pr_* off the main thread");
    let out = {
        // SAFETY: Swift passes the handle pr_ui_create returned, on the main thread, and no other
        // reference to it is alive here (deliveries below hold none across the callback).
        let handle = unsafe { &mut *ui };
        if handle.destroyed { return None; }
        let out = f(handle);
        let raised = std::mem::take(&mut handle.host.runtime_mut().state.outbox);
        handle.queue.extend(raised);
        if handle.delivering { return Some(out); }
        handle.delivering = true;
        out
    };
    loop {
        let (event, ctx, on_event) = {
            // SAFETY: as above; the handle is only freed below, by this outermost call.
            let handle = unsafe { &mut *ui };
            match handle.queue.pop_front() {
                Some(event) if !handle.destroyed => (event, handle.ctx, handle.on_event),
                _ => break,
            }
        };
        let (kind, a, b, text) = event;
        // A text with a NUL cannot be a C string: the event is dropped rather than sent without it.
        let text = match text.map(CString::new) {
            Some(Ok(t)) => Some(t),
            Some(Err(_)) => continue,
            None => None,
        };
        on_event(ctx, kind, a, b, text.as_ref().map_or(std::ptr::null(), |t| t.as_ptr()));
    }
    // SAFETY: as above.
    let handle = unsafe { &mut *ui };
    handle.delivering = false;
    if handle.destroyed {
        // SAFETY: pr_ui_destroy left the freeing to this call.
        drop(unsafe { Box::from_raw(ui) });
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
/// `wake_after` is null or points to a writable `f64`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pr_ui_frame(ui: *mut PRUi, wake_after: *mut f64) -> u32 {
    with(ui, |ui| {
        let now = Instant::now();
        let clock = ui.now();
        let rt = ui.host.runtime_mut();
        let focus = before_frame(rt, clock);
        // A cover was still decoding at the last build: the image cache's waker brought us here, so
        // build the view again to show it (nothing else in the state changed).
        if rt.state.images_waiting.get() {
            rt.update(|_, _| {});
        }
        if let Some(glide) = rt.state.glide {
            let (y, landed) = glide.at(now);
            rt.update(|s, tx| {
                tx.live_only();
                tx.scroll_to_instant(page::PAGE, 0.0, y);
                if landed { s.glide = None; }
            });
        }
        let frame = ui.host.frame();
        let s = &mut ui.host.runtime_mut().state;
        if let Some(offset) = ui.click.take()
            && !std::mem::take(&mut s.swallow)
        {
            s.emit(PR_EVENT_WORD_CLICKED, offset, 0, None);
        }
        // The word's line was measured after layout: glide it to the reading line.
        if let Some(m) = s.measured.take() {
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
        let animating = frame.animating || s.glide.is_some() || s.place.is_some() || importing || focus.animating;
        if !wake_after.is_null() {
            // The chrome's timer: a frame when it runs out, to start the fade.
            let timer = focus.due.map(|due| (due - clock).max(0.0));
            let wake = match (frame.wake_after_secs, timer) {
                (Some(a), Some(b)) => a.min(b),
                (a, b) => a.or(b).unwrap_or(-1.0),
            };
            // SAFETY: Swift passes a valid pointer or null.
            unsafe { *wake_after = wake };
        }
        (if frame.drew { PR_FRAME_DREW } else { 0 }) | (if animating { PR_FRAME_ANIMATING } else { 0 })
    })
    .unwrap_or(0)
}

/// Once a frame, before Rune steps it: the chrome's fade (chrome.rs) and the sidebar's slide. `now` is
/// on the chrome's clock. Builds the view again when the chrome starts or stops taking clicks, and
/// lays the pane out again while the sidebar slides (and once when it lands).
pub fn before_frame(rt: &mut rune::Runtime<Page>, now: f64) -> FrameFocus {
    rt.state.now = now;
    let step = chrome::step(&mut rt.state, now);
    let s = &rt.state;
    let sliding = s.sidebar.sliding(now);
    let pane = layout::pane(s.viewport, s.header(), s.sidebar_width());
    if step.rebuild || pane != s.pane {
        rt.update(relayout);
    }
    FrameFocus { animating: step.animating || sliding, due: step.due }
}

/// What `before_frame` found: a fade or slide is running; when the chrome's timer runs out.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct FrameFocus {
    pub animating: bool,
    pub due: Option<f64>,
}

/// The pane follows the window and the sidebar; the word goes back on the reading line if it moved.
fn relayout(s: &mut Page, tx: &mut rune::Tx) {
    let before = s.pane;
    s.set_viewport(s.viewport);
    if s.pane != before {
        s.place = Some(Placement::Instant);
        page::place(s, tx);
    }
}

/// Whether a click at (`x`, `y`) lands on the page's text: the page is the view, nothing is open
/// over it, and the point is in its pane above the control bar (to the bottom while it is hidden).
fn page_hit(s: &Page, x: f32, y: f32) -> bool {
    let Some(r) = &s.model.reader else { return false };
    if !r.loaded || r.look != model::Look::Page || r.contents.open || s.model.credits.is_some() { return false; }
    let left = s.viewport.0 - s.pane.0;
    let bar = if s.chrome.hit { layout::BAR_H } else { 0.0 };
    x >= left && y >= s.header() && y < s.viewport.1 - bar
}

/// A scroll over the page by hand (not momentum): the page stops following the word at once, and
/// Swift is told once (`PR_EVENT_SCROLLED`); "Back to the Word" turns it on again through the state.
fn hand_scroll(s: &mut Page, x: f32, y: f32, dx: f32, dy: f32) {
    if (dx == 0.0 && dy == 0.0) || !page_hit(s, x, y) { return; }
    s.glide = None;
    if s.follows {
        s.follows = false;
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
        let now = ui.now();
        let rt = ui.host.runtime_mut();
        rt.state.pointer = (x, y);
        chrome::pointer_moved(&mut rt.state, x, y, now);
        rt.pointer_move(x, y);
    });
}

/// A key went down: the reader's header and control bar show at once (Swift calls this from
/// keyDown, before it acts on the key).
#[unsafe(no_mangle)]
pub extern "C" fn pr_ui_show_chrome(ui: *mut PRUi) {
    with(ui, |ui| {
        let now = ui.now();
        chrome::show_now(&mut ui.host.runtime_mut().state, now);
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn pr_ui_pointer_leave(ui: *mut PRUi) {
    with(ui, |ui| {
        let rt = ui.host.runtime_mut();
        window::end_scrub(&mut rt.state);
        chrome::pointer_left(&mut rt.state);
        rt.pointer_leave();
    });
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
        if !momentum { hand_scroll(&mut rt.state, x, y, dx, dy); }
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

/// A rectangle in view points from the top left.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct PRRect {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
}

/// Where the control with this key was drawn in the last frame (for VoiceOver). False when it was
/// not drawn.
///
/// # Safety
/// `key` is a NUL-terminated UTF-8 string; `out` points to a writable `PRRect`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pr_ui_rect(ui: *mut PRUi, key: *const c_char, out: *mut PRRect) -> bool {
    if key.is_null() || out.is_null() { return false; }
    // SAFETY: the caller passes a C string.
    let key = unsafe { std::ffi::CStr::from_ptr(key) }.to_string_lossy();
    let Some(Some(([x, y, width, height], _))) = with(ui, |ui| ui.host.runtime().presented(&key)) else { return false };
    // SAFETY: the caller passes a writable PRRect.
    unsafe { *out = PRRect { x, y, width, height } };
    true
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
            s.shade.word = word;
            s.shade.sentence = sentence;
            if s.place.is_none() { s.place = Some(Placement::Animated); }
            page::place(s, tx);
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
        let now = ui.now();
        ui.host.runtime_mut().update(move |s, tx| {
            s.now = now;
            apply_model(s, tx, model);
        });
    });
}

/// Takes Swift's new state. `reader.follows` is the one source of truth: when Swift changes it
/// ("Back to the Word", its answer to a hand scroll, another book), the page follows suit.
fn apply_model(s: &mut Page, tx: &mut rune::Tx, model: model::Model) {
    let follows = |m: &model::Model| m.reader.as_ref().is_none_or(|r| r.follows);
    let (was, now) = (follows(&s.model), follows(&model));
    let open = |m: &model::Model| m.reader.as_ref().is_some_and(|r| r.contents.open);
    let opened = !open(&s.model) && open(&model);
    s.model = model;
    if opened { window::show_current_chapter(s, tx); }
    // The sidebar: it slides when its toolbar button asked for this change, otherwise (⌃⌘S, the View
    // menu) it switches at once.
    let shown = s.model.sidebar_shown;
    if (s.sidebar.to > 0.5) != shown {
        let slide = std::mem::take(&mut s.sidebar.slide_next) && !s.reduce_motion;
        s.sidebar.go(shown, s.now, slide);
        relayout(s, tx);
    }
    if was != now && s.follows != now {
        s.follows = now;
        s.glide = None;
        if now {
            s.place = Some(Placement::Animated);
            page::place(s, tx);
        }
    }
}

/// Where the view stays clear for the title bar's buttons: its height and the traffic lights' width.
#[unsafe(no_mangle)]
pub extern "C" fn pr_ui_set_title_bar(ui: *mut PRUi, height: f32, traffic_lights_width: f32) {
    with(ui, |ui| {
        ui.host.runtime_mut().update(|s, tx| {
            s.title_bar = (height.max(0.0), traffic_lights_width.max(0.0));
            relayout(s, tx);
        });
    });
}

#[cfg(test)]
mod tests;
