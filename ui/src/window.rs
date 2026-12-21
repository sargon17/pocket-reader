//! The whole window: the sidebar, the empty state, the reader (header, page, one word, cover,
//! control bar, capsules) and the overlays (contents, credits, importing, drop highlight).
//! Everything shown comes from `Page::model`; every click becomes an event for Swift (`Page::emit`).

use rune::{Align, Color, Cursor, Cx, El, Family, Icon, Image, Phase, PointerPress, Spring, SurfaceFit, TextStyle, Tx, col, el, icon, row, text};
use rune::ScrollSpec;

use crate::glyphs as g;
use crate::layout::{self, BAR_H, BAR_PAD, BUTTON, PLAY, TRANSPORT_GAP};
use crate::model::{Item, Look, Reader};
use crate::page::{self, Page};

use crate::events::{
    PR_EVENT_BACK, PR_EVENT_BACK_TO_WORD, PR_EVENT_CHAPTER, PR_EVENT_CONTENTS, PR_EVENT_DISMISS, PR_EVENT_DISMISS_NOTICE, PR_EVENT_FORWARD, PR_EVENT_HOME, PR_EVENT_MENU,
    PR_EVENT_OPEN_FILE, PR_EVENT_PLAY_ITEM, PR_EVENT_PASTE, PR_EVENT_SCRUB, PR_EVENT_SELECT, PR_EVENT_TOGGLE_PLAY, PR_EVENT_TOGGLE_SIDEBAR, PR_EVENT_VOICE, PR_MENU_BACK, PR_MENU_FORWARD, PR_MENU_OPTIONS,
    PR_MENU_ROW, PR_MENU_SHOW, PR_MENU_SPEED,
};

/// The colours of the window's chrome, made from the text colour Swift sends and the appearance.
#[derive(Clone, Copy)]
pub struct Pal {
    pub dark: bool,
    pub page: Color,
    pub sidebar: Color,
    pub label: Color,
    pub secondary: Color,
    pub tertiary: Color,
    pub separator: Color,
    pub hover: Color,
    pub control: Color,
    /// The selected row: a grey fill, no colour. The only colour in the window is the spoken word.
    pub selected: Color,
    pub bar: Color,
    pub panel: Color,
    pub scrim: Color,
}

impl Pal {
    pub fn new(s: &Page, dark: bool) -> Pal {
        let t = s.colors.text;
        let high = s.shade.high_contrast;
        let fade = |k: f32| t.alpha((t.a * k).min(1.0));
        let page = s.colors.background;
        Pal {
            dark,
            page,
            sidebar: if dark { Color::srgb_u8(38, 38, 40) } else { Color::srgb_u8(242, 242, 244) },
            label: if high { t.alpha(1.0) } else { t },
            secondary: fade(if high { 0.9 } else { 0.62 }),
            tertiary: fade(if high { 0.7 } else { 0.38 }),
            separator: t.alpha(if high { 0.4 } else { 0.12 }),
            hover: t.alpha(0.07),
            control: if dark { Color::WHITE.alpha(0.1) } else { Color::BLACK.alpha(0.055) },
            selected: if dark { Color::WHITE.alpha(0.1) } else { Color::BLACK.alpha(0.075) },
            bar: page.alpha(if dark { 0.8 } else { 0.78 }),
            panel: if dark { Color::srgb_u8(44, 44, 46) } else { Color::srgb_u8(252, 252, 253) },
            scrim: Color::BLACK.alpha(if dark { 0.45 } else { 0.25 }),
        }
    }
}

const SANS: fn(f32, f32) -> TextStyle = TextStyle::new;
fn tnum(size: f32, weight: f32) -> TextStyle { TextStyle::new(size, weight).features("'tnum' 1") }

pub fn view(s: &Page, cx: &mut Cx<Page>) -> El {
    let dark = cx.system_dark();
    let p = Pal::new(s, dark);
    s.images_waiting.set(false);
    let (w, h) = s.viewport;
    let sidebar_w = s.sidebar_width();
    let mut root = el().key("window").w_full().h_full().fill(p.sidebar);
    let mut split = row().key("split").pin(Some(0.0), Some(0.0), Some(0.0), Some(0.0));
    if sidebar_w > 0.0 {
        // While it slides, the sidebar keeps its width and its left part goes out of view.
        let full = sidebar(s, cx, &p, layout::sidebar_width(w), h).pin(None, Some(0.0), Some(0.0), Some(0.0));
        split = split.child(el().key("sidebar-slot").w(sidebar_w).h_full().clip_x().child(full));
    }
    root = root.child(split.child(detail(s, cx, &p)));
    let m = &s.model;
    if let Some(r) = m.reader.as_ref().filter(|r| r.contents.open) {
        root = root.child(contents_panel(s, &p, r));
    }
    if m.importing {
        root = root.child(importing(s, &p));
    }
    if let Some(credits) = &m.credits {
        root = root.child(credits_sheet(credits, &p, w, h));
    }
    if m.drop_target {
        root = root.child(el().key("drop").pin(Some(4.0), Some(4.0), Some(4.0), Some(4.0)).radius(12.0).border(3.0, p.label.alpha(0.35)).inert());
    }
    root
}

// MARK: Pieces

/// A control's press: it takes the click, so the click is not also a click on a word of the page.
/// Every press handler in the window goes through here.
fn pressable(el: El, on_press: impl Fn(&mut Page) + 'static) -> El {
    el.on_press(move |s: &mut Page| {
        s.swallow = true;
        on_press(s);
    })
}

/// A bare glyph button: no chrome until the pointer is over it.
#[allow(clippy::too_many_arguments)]
fn glyph_button(p: &Pal, key: &str, glyph: &'static Icon, size: f32, side: f32, color: Color, label: &str, on_press: impl Fn(&mut Page) + 'static) -> El {
    let button = col()
        .key(key.to_string())
        .role("button")
        .label(label.to_string())
        .w(side)
        .h(side)
        .center()
        .radius(7.0)
        .hover_fill(p.hover)
        .cursor(Cursor::Pointer)
        .press_color(p.secondary)
        .child(icon(glyph, size).color(color));
    pressable(button, on_press)
}

/// A press that opens a native menu below the control: the point is its bottom left.
fn menu_press(cx: &Cx<Page>, key: &str, kind: i64) -> impl Fn(&mut Page) + 'static {
    let rect = cx.layout(key);
    move |s: &mut Page| {
        let (x, y) = rect.map_or(s.pointer, |r| (r[0], r[1] + r[3] + 2.0));
        s.emit(PR_EVENT_MENU, kind, layout::pack_point(x, y), None);
    }
}

fn spinner(s: &Page, p: &Pal, size: f32) -> El { icon(&g::SPINNER, size).color(p.secondary).live_rotation(&s.spin) }

/// A cover at `w` x `h`, from its file or plain with the title.
pub fn cover(s: &Page, p: &Pal, path: Option<&str>, title: &str, author: Option<&str>, w: f32, h: f32) -> El {
    let side = w.max(h);
    let radius = (side * 0.02).max(3.0);
    let image = path.map(|path| s.images.file_resized(path, [w, h], s.scale, SurfaceFit::Fit));
    if image.as_ref().is_some_and(|i| !i.is_ready() && i.error().is_none()) { s.images_waiting.set(true); }
    if let Some(image) = image.as_ref().filter(|i| i.error().is_none()) {
        return el().w(w).h(h).radius(radius).pixels_fit(image.pixels(), SurfaceFit::Fit);
    }
    let base = col().w(w).h(h).radius(radius).clip_rounded(radius).fill(p.control).border(0.5, p.separator).center();
    if image.as_ref().is_some_and(|i| !i.is_ready() && i.error().is_none()) {
        return base;
    }
    if side < 120.0 {
        return base.child(icon(&g::TEXT_COVER, side * 0.34).color(p.secondary));
    }
    // From the width: a long word must fit across the cover.
    let serif = TextStyle::new(w * 0.1, 600.0).family(s.family);
    let mut inner = col().w_full().h_full().center().gap(side * 0.03).padding(w * 0.09);
    inner = inner.child(text(title.to_string()).font(serif).color(p.label).wrap().max_lines(6).align(Align::Center).w_full());
    if let Some(author) = author {
        inner = inner.child(text(author.to_string()).font(SANS(w * 0.06, 400.0)).color(p.secondary).wrap().max_lines(2).align(Align::Center).w_full());
    }
    base.child(inner)
}

// MARK: Sidebar

/// The sidebar toggle, the first control of the header (the reader's and the home view's). A click
/// slides the sidebar; ⌃⌘S and the View menu (Swift) switch it at once.
fn sidebar_toggle(s: &Page, p: &Pal) -> El {
    let label = if s.model.sidebar_shown { "Hide Sidebar" } else { "Show Sidebar" };
    glyph_button(p, "sidebar-toggle", &g::SIDEBAR, 16.0, BUTTON, p.secondary, label, |s| {
        s.sidebar.slide_next = true;
        s.emit(PR_EVENT_TOGGLE_SIDEBAR, 0, 0, None);
    })
}

/// Where a header's content starts: clear of the traffic lights while the sidebar is hidden (or
/// sliding), a small inset next to the sidebar.
fn header_start(s: &Page) -> f32 { (s.title_bar.1 + 12.0 - s.sidebar_width()).max(10.0) }

fn sidebar(s: &Page, cx: &mut Cx<Page>, p: &Pal, width: f32, _h: f32) -> El {
    let m = &s.model;
    // The top is the traffic lights' row only; Paste and Open sit in a bar at the bottom.
    let top = el().w_full().h(s.header());
    let home = home_row(p, m.selection.is_none());
    let list: El = if m.items.is_empty() {
        col().w_full().grow(1.0).center().child(text("No texts").font(SANS(13.0, 400.0)).color(p.tertiary))
    } else {
        let rows = m.items.iter().map(|item| library_row(s, cx, p, item, m.selection.as_deref() == Some(item.id.as_str())));
        col().key("library").w_full().grow(1.0).min_h(0.0).scroll(ScrollSpec { stick_bottom: false }).child(col().w_full().px(8.0).pb(8.0).gap(2.0).children(rows))
    };
    let bottom = row()
        .key("sidebar-bar")
        .w_full()
        .h(40.0)
        .px(8.0)
        .items_center()
        .gap(2.0)
        // Rune's sides are top, right, bottom, left.
        .border_sides([0.5, 0.0, 0.0, 0.0], p.separator)
        .child(glyph_button(p, "paste", &g::PASTE, 15.0, BUTTON, p.secondary, "Paste", |s| s.emit(PR_EVENT_PASTE, 0, 0, None)))
        .child(glyph_button(p, "open", &g::PLUS, 15.0, BUTTON, p.secondary, "Open File…", |s| s.emit(PR_EVENT_OPEN_FILE, 0, 0, None)));
    col()
        .key("sidebar")
        .w(width)
        .h_full()
        .fill(p.sidebar)
        .border_sides([0.0, 0.5, 0.0, 0.0], p.separator)
        .child(top)
        .child(home)
        .child(list)
        .child(bottom)
}

/// The Library row above the texts: selected while no text is.
fn home_row(p: &Pal, selected: bool) -> El {
    let mut r = row()
        .key("home")
        .role("row")
        .label("Library")
        .w_full()
        .px(8.0)
        .pb(6.0)
        .child(
            row()
                .key("home-row")
                .w_full()
                .h(32.0)
                .px(10.0)
                .gap(10.0)
                .items_center()
                .radius(8.0)
                .cursor(Cursor::Pointer)
                .fill(if selected { p.selected } else { Color::TRANSPARENT })
                .hover_fill(if selected { p.selected } else { p.hover })
                .child(icon(&g::HOME, 16.0).color(p.secondary))
                .child(text("Library").font(SANS(13.0, 500.0)).color(p.label)),
        );
    r = r.cursor(Cursor::Pointer);
    pressable(r, |s| s.emit(PR_EVENT_HOME, 0, 0, None))
}

fn library_row(s: &Page, _cx: &mut Cx<Page>, p: &Pal, item: &Item, selected: bool) -> El {
    let (title, secondary, tertiary) = (p.label, p.secondary, p.tertiary);
    let mut lines = col().grow(1.0).min_w(0.0).gap(2.0).child(text(item.title.clone()).font(SANS(13.0, 500.0)).color(title).wrap().max_lines(2).w_full());
    if let Some(author) = &item.author {
        lines = lines.child(text(author.clone()).font(SANS(12.0, 400.0)).color(secondary).truncate().w_full());
    }
    lines = lines.child(text(item.detail.clone()).font(tnum(12.0, 400.0)).color(tertiary).truncate().w_full());
    let id = item.id.clone();
    let menu_id = item.id.clone();
    let mut r = row()
        .key(format!("row-{}", item.id))
        .role("row")
        .label(item.title.clone())
        .w_full()
        .px(8.0)
        .py(6.0)
        .gap(12.0)
        .items_center()
        .radius(8.0)
        .cursor(Cursor::Pointer)
        .on_secondary_press(move |s: &mut Page, at: PointerPress, _: &mut Tx| {
            s.emit(PR_EVENT_MENU, PR_MENU_ROW, layout::pack_point(at.x, at.y), Some(menu_id.clone()));
        })
        .child(cover(s, p, item.cover.as_deref(), &item.title, item.author.as_deref(), 36.0, 52.0))
        .child(lines);
    r = if selected { r.fill(p.selected) } else { r.hover_fill(p.hover) };
    pressable(r, move |s| s.emit(PR_EVENT_SELECT, 0, 0, Some(id.clone())))
}

// MARK: Detail

fn detail(s: &Page, cx: &mut Cx<Page>, p: &Pal) -> El {
    let mut d = el().key("detail").grow(1.0).min_w(0.0).h_full().fill(p.page);
    let Some(r) = s.model.reader.as_ref() else {
        let body = if s.model.items.is_empty() { empty_state(s, p) } else { home(s, cx, p) };
        return d.child(body).child(home_header(s, p));
    };
    let header = s.header();
    if r.loaded {
        d = d.child(match r.look {
            Look::Page => page::content(s).pin(Some(0.0), Some(header), Some(0.0), Some(0.0)),
            Look::Word => word_view(s, p, r),
            Look::Cover => cover_view(s, cx, p, r),
        });
    }
    d = d.child(chrome(header_bar(s, cx, p, r), s));
    d = d.child(capsules(s, cx, p, r));
    if r.loaded {
        d = d.child(progress_line(s, p, r.progress));
    }
    d = d.child(chrome(control_bar(s, cx, p, r), s));
    d
}

/// The header or the bar under focus while listening (chrome.rs): its opacity follows the fade, and
/// once it is mostly gone it takes no clicks, which then go to the page.
fn chrome(bar: El, s: &Page) -> El {
    let bar = bar.live_opacity(&s.chrome.opacity);
    if s.chrome.hit { bar } else { bar.inert() }
}

/// What stays while the chrome is hidden: a 2 pt line along the bottom of the pane, the part read a
/// little stronger than the rest. No labels.
fn progress_line(s: &Page, p: &Pal, progress: f64) -> El {
    let shown = s.scrub.unwrap_or(progress).clamp(0.0, 1.0) as f32;
    el().key("progress-line")
        .pin(Some(0.0), None, Some(0.0), Some(0.0))
        .h(2.0)
        .fill(p.label.alpha(0.1))
        .live_opacity(&s.chrome.rest)
        .inert()
        .child(el().w_frac(shown).h_full().fill(p.label.alpha(0.4)))
}

fn empty_state(s: &Page, p: &Pal) -> El {
    let e = &s.model.empty;
    let button = |key: &'static str, label: &'static str, kind: u32| {
        let b = col()
            .key(key)
            .role("button")
            .label(label)
            .px(14.0)
            .h(26.0)
            .center()
            .radius(7.0)
            .fill(p.control)
            .hover_fill(p.separator)
            .cursor(Cursor::Pointer)
            .child(text(label).font(SANS(13.0, 400.0)).color(p.label));
        pressable(b, move |s| s.emit(kind, 0, 0, None))
    };
    col()
        .key("empty")
        .pin(Some(0.0), Some(s.header()), Some(0.0), Some(0.0))
        .center()
        .gap(10.0)
        .px(40.0)
        .child(icon(&g::WAVEFORM, 38.0).color(p.tertiary))
        .child(text(e.title.clone()).font(SANS(20.0, 600.0)).color(p.label).align(Align::Center))
        .child(text(e.body.clone()).font(SANS(13.0, 400.0)).color(p.secondary).wrap().max_w(340.0).align(Align::Center))
        .child(row().gap(8.0).mt(8.0).child(button("empty-paste", "Paste Text", PR_EVENT_PASTE)).child(button("empty-open", "Open File…", PR_EVENT_OPEN_FILE)))
}

// MARK: Home

/// The home view's header: the sidebar toggle and "Library", on the same backdrop as the reader's.
fn home_header(s: &Page, p: &Pal) -> El {
    row()
        .key("home-header")
        .pin(Some(0.0), Some(0.0), Some(0.0), None)
        .h(s.header())
        .pl(header_start(s))
        .pr(14.0)
        .items_center()
        .fill(p.bar)
        .backdrop_blur(24.0)
        .child(el().pin(Some(0.0), None, Some(0.0), Some(0.0)).h(0.5).fill(p.separator))
        .child(sidebar_toggle(s, p))
        .child(text("Library").font(SANS(13.0, 600.0)).color(p.label).ml(8.0))
}

/// The widest the home view's column gets, and the space between shelf tiles.
pub const HOME_W: f32 = 880.0;
const TILE_GAP: f32 = 24.0;
const TILE_W: f32 = 132.0;

/// No text selected: the last text started and not finished (Continue), then every text as a cover.
fn home(s: &Page, cx: &mut Cx<Page>, p: &Pal) -> El {
    let m = &s.model;
    let width = (s.pane.0 - 64.0).clamp(160.0, HOME_W);
    let mut column = col().key("home-column").w(width).gap(32.0);
    if let Some(item) = m.items.iter().find(|i| i.progress > 0.0 && i.progress < 1.0) {
        column = column.child(col().gap(12.0).child(section_label(p, "Continue")).child(continue_card(s, p, item)));
    }
    let columns = (((width + TILE_GAP) / (TILE_W + TILE_GAP)).floor() as usize).max(1);
    let tile_w = ((width - TILE_GAP * (columns - 1) as f32) / columns as f32).min(TILE_W * 1.25);
    let rows = m.items.chunks(columns).map(|chunk| row().w_full().gap(TILE_GAP).items_start().children(chunk.iter().map(|item| shelf_tile(s, cx, p, item, tile_w))));
    column = column.child(col().gap(12.0).child(section_label(p, "Library")).child(col().key("shelf").w_full().gap(28.0).children(rows)));
    col()
        .key("home")
        .pin(Some(0.0), Some(s.header()), Some(0.0), Some(0.0))
        .scroll(ScrollSpec { stick_bottom: false })
        .child(col().w_full().items_center().pt(28.0).pb(40.0).child(column))
}

fn section_label(p: &Pal, title: &str) -> El { text(title.to_string()).font(SANS(15.0, 600.0)).color(p.label) }

/// The last text started: its cover, title, author, how far, and Play.
fn continue_card(s: &Page, p: &Pal, item: &Item) -> El {
    let id = item.id.clone();
    let play_id = item.id.clone();
    let (y, blur, alpha) = if p.dark { (3.0, 10.0, 0.3) } else { (4.0, 14.0, 0.18) };
    let cover = pressable(
        cover(s, p, item.cover.as_deref(), &item.title, item.author.as_deref(), 96.0, 140.0).shadow(y, blur, Color::BLACK.alpha(alpha)).cursor(Cursor::Pointer),
        move |s| s.emit(PR_EVENT_SELECT, 0, 0, Some(id.clone())),
    );
    let mut lines = col().grow(1.0).min_w(0.0).gap(4.0).child(text(item.title.clone()).font(SANS(20.0, 600.0)).color(p.label).wrap().max_lines(2).w_full());
    if let Some(author) = &item.author {
        lines = lines.child(text(author.clone()).font(SANS(13.0, 400.0)).color(p.secondary).truncate().w_full());
    }
    let shown = item.progress.clamp(0.0, 1.0) as f32;
    let bar = el().w(240.0).h(4.0).radius(2.0).fill(p.separator).mt(10.0).child(el().w_frac(shown).h_full().radius(2.0).fill(p.label.alpha(0.55)));
    lines = lines.child(bar).child(text(item.detail.clone()).font(tnum(12.0, 400.0)).color(p.tertiary).truncate().w_full());
    let play = row()
        .key("continue-play")
        .role("button")
        .label(format!("Play {}", item.title))
        .h(30.0)
        .px(14.0)
        .gap(6.0)
        .mt(12.0)
        .items_center()
        .radius(15.0)
        .fill(p.label)
        .cursor(Cursor::Pointer)
        .child(icon(&g::PLAY, 12.0).color(p.page))
        .child(text("Play").font(SANS(13.0, 500.0)).color(p.page));
    lines = lines.child(row().child(pressable(play, move |s| s.emit(PR_EVENT_PLAY_ITEM, 0, 0, Some(play_id.clone())))));
    row().key("continue").w_full().padding(20.0).gap(24.0).items_center().radius(14.0).fill(p.control).child(cover).child(lines)
}

/// A text on the shelf: its cover, title and how far. A click opens it; a right click is its menu.
fn shelf_tile(s: &Page, _cx: &mut Cx<Page>, p: &Pal, item: &Item, w: f32) -> El {
    let id = item.id.clone();
    let menu_id = item.id.clone();
    let tile = col()
        .key(format!("tile-{}", item.id))
        .role("button")
        .label(item.title.clone())
        .w(w)
        .gap(4.0)
        .cursor(Cursor::Pointer)
        .on_secondary_press(move |s: &mut Page, at: PointerPress, _: &mut Tx| {
            s.emit(PR_EVENT_MENU, PR_MENU_ROW, layout::pack_point(at.x, at.y), Some(menu_id.clone()));
        })
        .child(shelf_cover(s, p, item, w, (w * 1.45).round()).mb(6.0))
        .child(text(item.title.clone()).font(SANS(12.0, 500.0)).color(p.label).wrap().max_lines(2).w_full())
        .child(text(item.detail.clone()).font(tnum(11.0, 400.0)).color(p.tertiary).truncate().w_full());
    pressable(tile, move |s| s.emit(PR_EVENT_SELECT, 0, 0, Some(id.clone())))
}

/// A cover in its shelf box, at its own shape and on the box's bottom, as books stand on a shelf.
/// One image request, at the box's size, as `cover` makes it: a second size would load again.
fn shelf_cover(s: &Page, p: &Pal, item: &Item, w: f32, h: f32) -> El {
    let plain = || cover(s, p, item.cover.as_deref(), &item.title, item.author.as_deref(), w, h);
    let Some(image) = item.cover.as_deref().map(|path| s.images.file_resized(path, [w, h], s.scale, SurfaceFit::Fit)) else { return plain() };
    // Until the image is in, its size can be missing or zero: `cover` draws the box and asks for a frame.
    let Some([iw, ih]) = image.intrinsic_size().filter(|[iw, ih]| image.is_ready() && image.error().is_none() && *iw >= 1.0 && *ih >= 1.0) else { return plain() };
    let (cw, ch) = fit_box(iw / ih, w, h);
    let radius = (cw.max(ch) * 0.02).max(3.0);
    col().w(w).h(h).justify_end().items_start().child(el().w(cw.round()).h(ch.round()).radius(radius).pixels_fit(image.pixels(), SurfaceFit::Fit))
}

fn header_bar(s: &Page, cx: &mut Cx<Page>, p: &Pal, r: &Reader) -> El {
    let mut titles = col().grow(1.0).min_w(0.0).gap(1.0).child(text(r.title.clone()).font(SANS(13.0, 600.0)).color(p.label).truncate().w_full());
    if !r.subtitle.is_empty() {
        titles = titles.child(text(r.subtitle.clone()).font(SANS(11.0, 400.0)).color(p.secondary).truncate().w_full());
    }
    let contents = glyph_button(p, "contents", &g::CONTENTS, 15.0, BUTTON, p.secondary, "Contents", |s| s.emit(PR_EVENT_CONTENTS, 0, 0, None));
    let options = glyph_button(p, "options", &g::OPTIONS, 15.0, BUTTON, p.secondary, "Options", menu_press(cx, "options", PR_MENU_OPTIONS));
    // The same backdrop as the control bar, with a hairline where the page goes under it.
    row()
        .key("header")
        .pin(Some(0.0), Some(0.0), Some(0.0), None)
        .h(s.header())
        .pl(header_start(s))
        .pr(14.0)
        .items_center()
        .gap(2.0)
        .fill(p.bar)
        .backdrop_blur(24.0)
        .child(el().pin(Some(0.0), None, Some(0.0), Some(0.0)).h(0.5).fill(p.separator))
        .child(sidebar_toggle(s, p))
        .child(titles.ml(8.0))
        .child(contents)
        .child(options)
}

// MARK: The text views

fn word_view(s: &Page, p: &Pal, r: &Reader) -> El {
    let (w, _) = s.pane;
    let (size, cell) = layout::word_size(w, r.before.chars().count(), r.after.chars().count());
    let x = w * 0.4;
    let font = TextStyle::new(size, 500.0).family(Family::SystemMono);
    let shade = p.label.alpha(p.label.a * 0.6);
    let part = |t: String, width: f32, color: Color| row().w(width).h_full().items_center().child(text(t).font(font).color(color).nowrap());
    let word = row()
        .key("word")
        .pin(Some(0.0), Some(s.header()), Some(0.0), Some(BAR_H))
        .cursor(Cursor::Pointer)
        .label(r.word.clone())
        .child(part(r.before.clone(), x - cell / 2.0, shade).justify_end())
        .child(part(r.letter.clone(), cell, p.label).justify_center())
        .child(part(r.after.clone(), (w - x - cell / 2.0).max(0.0), shade).justify_start());
    pressable(word, |s| s.emit(PR_EVENT_TOGGLE_PLAY, 0, 0, None))
}

/// The largest box with this aspect ratio inside `w` x `h`.
pub fn fit_box(aspect: f32, w: f32, h: f32) -> (f32, f32) {
    if w / h > aspect { (h * aspect, h) } else { (w, w / aspect) }
}

fn cover_view(s: &Page, cx: &mut Cx<Page>, p: &Pal, r: &Reader) -> El {
    let (w, h) = s.pane;
    let avail_h = (h - layout::BAR_H).max(1.0);
    let side = (avail_h - 64.0).min((w - 96.0) * 1.5).max(1.0);
    let known: Option<Image> = r.cover.as_deref().map(|path| s.images.file_resized(path, [side, side], s.scale, SurfaceFit::Fit)).filter(|i| i.error().is_none());
    let aspect = known.as_ref().and_then(|i| i.intrinsic_size()).map_or(2.0 / 3.0, |[iw, ih]| iw / ih.max(1.0));
    let (bw, bh) = fit_box(aspect, (w - 64.0).max(1.0), side);
    let reduce = cx.is_reduced_motion() || s.reduce_motion;
    let k = if r.playing || reduce { 1.0 } else { 0.92 };
    // On a dark page a wide black shadow reads as a halo: closer and lighter there.
    let (y, blur, alpha) = if p.dark { (6.0, 22.0, 0.3) } else { (12.0, 48.0, 0.25) };
    let c = cover(s, p, r.cover.as_deref(), &r.title, None, bw, bh)
        .shadow(y, blur, Color::BLACK.alpha(alpha))
        .scale(k)
        .scale_motion(Spring::new(0.4, 0.0));
    let view = col().key("cover").pin(Some(0.0), Some(s.header()), Some(0.0), Some(BAR_H)).center().cursor(Cursor::Pointer).child(c);
    pressable(view, |s| s.emit(PR_EVENT_TOGGLE_PLAY, 0, 0, None))
}

// MARK: Capsules

fn capsule(p: &Pal) -> El {
    row()
        .px(16.0)
        .py(9.0)
        .gap(7.0)
        .items_center()
        .radius(20.0)
        .fill(if p.dark { Color::srgb_u8(58, 58, 60).alpha(0.86) } else { Color::srgb_u8(250, 250, 250).alpha(0.86) })
        .backdrop_blur(16.0)
        .border(0.5, p.separator)
        .shadow(4.0, 24.0, Color::BLACK.alpha(0.14))
}

fn capsules(s: &Page, _cx: &mut Cx<Page>, p: &Pal, r: &Reader) -> El {
    let slot = row().key("capsules").pin(Some(0.0), None, Some(0.0), Some(BAR_H + 12.0)).justify_center();
    if let Some(message) = &r.notice {
        let notice = capsule(p)
            .key("notice")
            .role("button")
            .label(message.clone())
            .max_w((s.pane.0 - 48.0).max(120.0))
            .cursor(Cursor::Pointer)
            .child(text(message.clone()).font(SANS(13.0, 400.0)).color(p.label).wrap().max_lines(3).align(Align::Center));
        return slot.child(pressable(notice, |s| s.emit(PR_EVENT_DISMISS_NOTICE, 0, 0, None)));
    }
    if r.look == Look::Page && !r.follows {
        let back = capsule(p)
            .key("back-to-word")
            .role("button")
            .label("Back to the Word")
            .cursor(Cursor::Pointer)
            .child(icon(&g::TO_WORD, 13.0).color(p.label))
            .child(text("Back to the Word").font(SANS(13.0, 500.0)).color(p.label));
        return slot.child(pressable(back, |s| s.emit(PR_EVENT_BACK_TO_WORD, 0, 0, None)));
    }
    slot.inert()
}

// MARK: Control bar

fn scrubber(s: &Page, p: &Pal, progress: f64) -> El {
    let active = s.scrub_hover || s.scrub.is_some();
    let shown = s.scrub.unwrap_or(progress).clamp(0.0, 1.0) as f32;
    let fill = p.label.alpha(if s.scrub.is_some() { 0.8 } else { 0.5 });
    let thick = if active { 6.0 } else { 3.0 };
    col()
        .key("scrubber")
        .role("slider")
        .label("Position in the text")
        .w_full()
        .h(14.0)
        .justify_center()
        .cursor(Cursor::Pointer)
        .on_hover_change(|s: &mut Page, on: bool, _: &mut Tx| s.scrub_hover = on)
        .on_drag(|s: &mut Page, d: &mut rune::Drag, _: &mut Tx| {
            let f = (d.x / d.w.max(1.0)).clamp(0.0, 1.0) as f64;
            s.swallow = true;
            match d.phase {
                Phase::Down => {
                    s.scrub_ended = false;
                    s.scrub = Some(f);
                    s.emit(PR_EVENT_SCRUB, scrub_place(f), 0, None);
                }
                // The drag already ended (the pointer left the view): the rest of it is ignored.
                _ if s.scrub_ended => {}
                Phase::Move => {
                    s.scrub = Some(f);
                    s.emit(PR_EVENT_SCRUB, scrub_place(f), 0, None);
                }
                Phase::Up => {
                    s.scrub = None;
                    s.emit(PR_EVENT_SCRUB, scrub_place(f), 1, None);
                }
            }
        })
        .child(
            row()
                .w_full()
                .h(thick)
                .radius(3.0)
                .clip_rounded(3.0)
                .fill(p.label.alpha(0.12))
                .animated_height(thick, Spring::new(0.2, 0.0))
                .child(el().w_frac(shown).h_full().radius(3.0).fill(fill)),
        )
}

fn scrub_place(f: f64) -> i64 { (f * 1_000_000.0).round() as i64 }

/// The pointer left the view while the scrubber was dragged (its release may never come): go to
/// the last place now, as a release would, and ignore the rest of that drag.
pub fn end_scrub(s: &mut Page) {
    if let Some(f) = s.scrub.take() {
        s.scrub_ended = true;
        s.emit(PR_EVENT_SCRUB, scrub_place(f), 1, None);
    }
}

fn control_bar(s: &Page, cx: &mut Cx<Page>, p: &Pal, r: &Reader) -> El {
    let items = layout::bar_items(s.pane.0, &r.page_label, &r.time_left, &r.speed);
    let sec = p.secondary;
    let play = glyph_button(p, "play", if r.playing { &g::PAUSE } else { &g::PLAY }, 24.0, PLAY, p.label, if r.playing { "Pause" } else { "Play" }, |s| s.emit(PR_EVENT_TOGGLE_PLAY, 0, 0, None));
    let voice = glyph_button(p, "voice", if r.voice_on { &g::SPEAKER_ON } else { &g::SPEAKER_OFF }, 15.0, BUTTON, sec, if r.voice_on { "Voice On" } else { "Voice Off" }, |s| s.emit(PR_EVENT_VOICE, 0, 0, None));
    let back = glyph_button(p, "back", &g::BACK, 15.0, BUTTON, sec, "Back One Sentence", |s| s.emit(PR_EVENT_BACK, 0, 0, None)).on_secondary_press(
        move |s: &mut Page, at: PointerPress, _: &mut Tx| s.emit(PR_EVENT_MENU, PR_MENU_BACK, layout::pack_point(at.x, at.y), None),
    );
    let forward = glyph_button(p, "forward", &g::FORWARD, 15.0, BUTTON, sec, "Forward One Sentence", |s| s.emit(PR_EVENT_FORWARD, 0, 0, None)).on_secondary_press(
        move |s: &mut Page, at: PointerPress, _: &mut Tx| s.emit(PR_EVENT_MENU, PR_MENU_FORWARD, layout::pack_point(at.x, at.y), None),
    );
    let look_glyph = match r.look {
        Look::Page => &g::LOOK_PAGE,
        Look::Word => &g::LOOK_WORD,
        Look::Cover => &g::LOOK_COVER,
    };
    let show = glyph_button(p, "show", look_glyph, 15.0, BUTTON, sec, "Show", menu_press(cx, "show", PR_MENU_SHOW));
    let transport = row().pin(Some(0.0), Some(0.0), Some(0.0), None).h(PLAY).justify_center().items_center().gap(TRANSPORT_GAP).child(voice).child(back).child(play).child(forward).child(show);

    let text_button = |key: &'static str, label: String, on_press: Box<dyn Fn(&mut Page)>| {
        let b = col()
            .key(key)
            .role("button")
            .label(label.clone())
            .px(6.0)
            .h(24.0)
            .center()
            .radius(6.0)
            .hover_fill(p.hover)
            .cursor(Cursor::Pointer)
            .child(text(label).font(tnum(13.0, 400.0)).color(sec).nowrap());
        pressable(b, on_press)
    };
    let mut left = row().pin(Some(-6.0), Some(0.0), None, Some(0.0)).items_center();
    if items.page_label {
        left = left.child(text_button("page-label", r.page_label.clone(), Box::new(|s| s.emit(PR_EVENT_CONTENTS, 0, 0, None))));
    }
    let mut right = row().pin(None, Some(0.0), Some(0.0), Some(0.0)).items_center().gap(6.0);
    right = right.child(text_button("speed", r.speed.clone(), Box::new(menu_press(cx, "speed", PR_MENU_SPEED))));
    if items.time_left {
        right = right.child(text(r.time_left.clone()).key("time-left").font(tnum(13.0, 400.0)).color(sec).nowrap());
    }
    let controls = el().w_full().h(PLAY).child(left).child(transport).child(right);
    col()
        .key("bar")
        .pin(Some(0.0), None, Some(0.0), Some(0.0))
        .h(BAR_H)
        .px(BAR_PAD)
        .pt(9.0)
        .gap(7.0)
        .fill(p.bar)
        .backdrop_blur(24.0)
        .child(el().pin(Some(0.0), Some(0.0), Some(0.0), None).h(0.5).fill(p.separator))
        .child(scrubber(s, p, r.progress))
        .child(controls)
}

// MARK: Overlays

fn scrim(key: &'static str, color: Color) -> El {
    pressable(el().key(key).pin(Some(0.0), Some(0.0), Some(0.0), Some(0.0)).fill(color), |s| s.emit(PR_EVENT_DISMISS, 0, 0, None))
}

/// Where the current chapter's row sits when the contents panel opens: a little above the middle
/// of its list.
const CURRENT_CHAPTER_Y: f32 = 120.0;

/// The contents panel just opened: scroll its list to the current chapter.
pub fn show_current_chapter(s: &Page, tx: &mut Tx) {
    let Some(r) = &s.model.reader else { return };
    if let Some(i) = r.contents.chapters.iter().position(|c| c.current) {
        tx.scroll_key_center_at(format!("chapter-{i}"), CURRENT_CHAPTER_Y);
    }
}

fn contents_panel(s: &Page, p: &Pal, r: &Reader) -> El {
    let c = &r.contents;
    // Ends above the control bar, so the last row never sits over the transport.
    let room = s.pane.1 - (s.header() - 6.0) - BAR_H - 8.0;
    let height = if c.chapters.is_empty() { 200.0f32 } else { 460.0 }.min(room.max(160.0));
    let numbers = c.numbers.iter().fold(row().grow(1.0).items_start().gap(8.0), |row_, n| {
        row_.child(col().grow(1.0).gap(2.0).child(text(n.value.clone()).font(tnum(20.0, 600.0)).color(p.label).nowrap()).child(text(n.label.clone()).font(SANS(11.0, 400.0)).color(p.secondary).nowrap()))
    });
    let head = row().w_full().padding(14.0).gap(14.0).items_center().child(cover(s, p, r.cover.as_deref(), &r.title, None, 48.0, 72.0)).child(numbers);
    let body: El = if c.chapters.is_empty() {
        col().w_full().grow(1.0).center().child(text(c.empty.clone()).font(SANS(13.0, 400.0)).color(p.secondary))
    } else {
        let rows = c.chapters.iter().enumerate().map(|(i, ch)| {
            let weight = if ch.current { 600.0 } else { 400.0 };
            let mut line = row().w_full().px(14.0).py(5.0).gap(10.0).items_center().cursor(Cursor::Pointer).hover_fill(p.hover).key(format!("chapter-{i}"));
            line = line.child(text(ch.title.clone()).font(SANS(13.0, weight)).color(p.label).truncate().grow(1.0).min_w(0.0).ml(if ch.level > 0 { 16.0 } else { 0.0 }));
            if ch.current {
                line = line.child(icon(&g::BOOKMARK, 11.0).color(p.label));
            }
            line = line.child(text(ch.page.clone()).font(tnum(13.0, 400.0)).color(p.secondary).nowrap());
            pressable(line, move |s| s.emit(PR_EVENT_CHAPTER, i as i64, 0, None))
        });
        col().key("chapters").w_full().grow(1.0).min_h(0.0).scroll(ScrollSpec { stick_bottom: false }).child(col().w_full().py(4.0).children(rows))
    };
    let panel = col()
        .key("contents-panel")
        .pin(None, Some(s.header() - 6.0), Some(12.0), None)
        .w(360.0)
        .h(height)
        .radius(12.0)
        .clip_rounded(12.0)
        .fill(p.panel)
        .border(0.5, p.separator)
        .shadow(10.0, 40.0, Color::BLACK.alpha(if p.dark { 0.5 } else { 0.22 }))
        .hit()
        .child(head)
        .child(el().w_full().h(0.5).fill(p.separator))
        .child(body);
    let panel = pressable(panel, |_| {});
    el().key("contents").pin(Some(0.0), Some(0.0), Some(0.0), Some(0.0)).child(scrim("contents-scrim", Color::TRANSPARENT)).child(panel)
}

fn credits_sheet(credits: &str, p: &Pal, w: f32, h: f32) -> El {
    let paragraphs = credits.split("\n\n").map(|t| text(t.trim().to_string()).font(SANS(12.0, 400.0)).color(p.label).wrap().w_full());
    let done = col()
        .key("credits-done")
        .role("button")
        .label("Done")
        .px(16.0)
        .h(26.0)
        .center()
        .radius(7.0)
        .fill(p.label)
        .cursor(Cursor::Pointer)
        .child(text("Done").font(SANS(13.0, 500.0)).color(p.page));
    // The page under the sheet must not take this click as a word click once the sheet is gone.
    let done = pressable(done, |s| s.emit(PR_EVENT_DISMISS, 0, 0, None));
    let sheet = col()
        .key("credits-sheet")
        .w(560.0f32.min(w - 48.0))
        .h(520.0f32.min(h - 48.0))
        .radius(14.0)
        .clip_rounded(14.0)
        .fill(p.panel)
        .border(0.5, p.separator)
        .shadow(14.0, 56.0, Color::BLACK.alpha(0.35))
        .hit()
        .child(col().key("credits-text").w_full().grow(1.0).min_h(0.0).scroll(ScrollSpec { stick_bottom: false }).child(col().w_full().padding(20.0).gap(10.0).children(paragraphs)))
        .child(el().w_full().h(0.5).fill(p.separator))
        .child(row().w_full().padding(12.0).justify_end().child(done));
    let sheet = pressable(sheet, |_| {});
    el().key("credits").pin(Some(0.0), Some(0.0), Some(0.0), Some(0.0)).child(scrim("credits-scrim", p.scrim)).child(col().pin(Some(0.0), Some(0.0), Some(0.0), Some(0.0)).center().child(sheet))
}

fn importing(s: &Page, p: &Pal) -> El {
    let panel = row()
        .key("importing-panel")
        .padding(24.0)
        .gap(12.0)
        .items_center()
        .radius(12.0)
        .fill(p.panel)
        .border(0.5, p.separator)
        .shadow(8.0, 32.0, Color::BLACK.alpha(0.25))
        .child(spinner(s, p, 18.0))
        .child(text("Opening…").font(SANS(13.0, 400.0)).color(p.label));
    col().key("importing").pin(Some(0.0), Some(0.0), Some(0.0), Some(0.0)).center().inert().child(panel)
}
