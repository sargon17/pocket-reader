//! Sizes and the responsive rules of the window (ui/CONTRACT.md), as plain functions.

/// The control bar's height; the page runs under it.
pub const BAR_H: f32 = 80.0;
/// The smallest title bar height the header uses, when Swift reports none.
pub const MIN_HEADER: f32 = 44.0;
/// A glyph button's side.
pub const BUTTON: f32 = 28.0;
/// The play button's side.
pub const PLAY: f32 = 36.0;
/// The gap between two transport buttons.
pub const TRANSPORT_GAP: f32 = 20.0;
/// The bar's side padding.
pub const BAR_PAD: f32 = 20.0;
/// One character of the bar's 13 pt monospaced-digit text, rounded up so an estimate is never short.
pub const CHAR_W: f32 = 7.6;

/// The sidebar is 260 pt wide, and 220 pt below 860 pt of window width.
pub fn sidebar_width(window_w: f32) -> f32 { if window_w < 860.0 { 220.0 } else { 260.0 } }

/// The transport: voice, back, play, forward, show.
pub fn transport_width() -> f32 { BUTTON * 4.0 + PLAY + TRANSPORT_GAP * 4.0 }

pub fn text_width(s: &str) -> f32 { s.chars().count() as f32 * CHAR_W }

/// Which of the bar's droppable labels fit. From narrow to wide, the page label goes first, then
/// the time left; the transport and the speed always show.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct BarItems {
    pub page_label: bool,
    pub time_left: bool,
}

/// What the bar shows in a pane `pane_w` wide. The transport is centred, so each side has
/// half the pane minus half the transport, the padding and a gap.
pub fn bar_items(pane_w: f32, page_label: &str, time_left: &str, speed: &str) -> BarItems {
    let side = pane_w / 2.0 - transport_width() / 2.0 - BAR_PAD - 16.0;
    let speed_w = text_width(speed);
    let right = speed_w + 12.0 + text_width(time_left);
    let time = !time_left.is_empty() && right <= side;
    // The page label goes first: it needs the right group's room plus some slack.
    let page = time && !page_label.is_empty() && text_width(page_label) <= side && right + 48.0 <= side;
    BarItems { page_label: page, time_left: time }
}

/// The detail pane's size: right of the sidebar (`sidebar` wide as drawn, 0 when hidden), below the header.
pub fn pane(window: (f32, f32), header: f32, sidebar: f32) -> (f32, f32) {
    ((window.0 - sidebar).max(1.0), (window.1 - header).max(1.0))
}

/// The sidebar toggle, right of the traffic lights: its left edge.
pub fn sidebar_button_x(traffic_lights_width: f32) -> f32 { traffic_lights_width.max(8.0) + 6.0 }

/// A menu's anchor packed as the header says: `(x << 32) | (y & 0xffffffff)`, whole points.
pub fn pack_point(x: f32, y: f32) -> i64 { ((x.round() as i32 as i64) << 32) | (y.round() as i32 as u32 as i64) }

/// The one-word view: the font size and the cell width of its monospaced letters, so the focus
/// letter sits 40 % across and long words shrink to fit. `before` and `after` are character counts.
pub fn word_size(width: f32, before: usize, after: usize) -> (f32, f32) {
    let (x, margin, ratio) = (width * 0.4, 24.0, 0.62);
    let size = 64.0f32
        .min((x - margin) / (ratio * (before as f32 + 0.5)))
        .min((width - x - margin) / (ratio * (after as f32 + 0.5)))
        .max(8.0);
    (size, size * ratio)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_bar_drops_the_page_label_then_the_time_left_and_never_the_speed() {
        let (page, time, speed) = ("Page 58 of 489", "5 h 10 min left", "1.5×");
        let mut last = bar_items(5000.0, page, time, speed);
        assert_eq!(last, BarItems { page_label: true, time_left: true });
        let mut order = Vec::new();
        for w in (300..5000).rev().step_by(4) {
            let now = bar_items(w as f32, page, time, speed);
            if now != last { order.push(now); last = now; }
        }
        assert_eq!(order, vec![BarItems { page_label: false, time_left: true }, BarItems { page_label: false, time_left: false }]);
    }

    #[test]
    fn at_the_minimum_window_the_bar_fits() {
        let w = 720.0 - sidebar_width(720.0);
        let items = bar_items(w, "Page 5,058 of 12,489", "12 h 10 min left", "1.25×");
        assert!(!items.page_label);
        // The longest speed still clears the transport.
        assert!(text_width("1.25×") <= w / 2.0 - transport_width() / 2.0 - BAR_PAD);
    }

    #[test]
    fn the_sidebar_narrows_below_860() {
        assert_eq!(sidebar_width(859.0), 220.0);
        assert_eq!(sidebar_width(860.0), 260.0);
    }

    #[test]
    fn a_point_packs_and_unpacks_as_the_header_does() {
        for (x, y) in [(12.0, 34.0), (-5.0, 700.0), (1400.0, 0.0)] {
            let b = pack_point(x, y);
            assert_eq!(((b >> 32) as i32, (b & 0xffffffff) as i32), (x as i32, y as i32));
        }
    }

    #[test]
    fn a_long_word_shrinks_and_the_focus_letter_stays_put() {
        let (short, _) = word_size(800.0, 1, 3);
        let (long, _) = word_size(800.0, 12, 14);
        assert_eq!(short, 64.0);
        assert!(long < short && long >= 8.0);
    }
}
