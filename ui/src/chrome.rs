//! Focus while listening: while the reader plays and nobody touches the window, the reader's header
//! and control bar fade out and only a thin progress line stays at the bottom of the pane. A moved
//! pointer or a key brings them back. Opacity only; the times come from the approved design:
//! show 150 ms on a strong ease-out (a key shows at once), hide 300 ms on `ease`, from wherever the
//! fade is when it turns.
//!
//! Time is plain seconds on one clock the caller picks (the app: since the handle was made; the
//! tests: the runtime's virtual clock), so the timer is tested without waiting.

use rune::Live;

use crate::page::{Page, cubic_bezier};

/// How long the window waits with no pointer movement and no key before the chrome fades out.
pub const IDLE: f64 = 2.0;
pub const SHOW: f64 = 0.15;
pub const HIDE: f64 = 0.3;
/// While the pointer stays in these bands of the reader pane, the chrome never hides.
pub const TOP_ZONE: f32 = 52.0;
pub const BOTTOM_ZONE: f32 = 96.0;
/// Below this opacity the chrome takes no clicks: they go to the page.
pub const HIT: f32 = 0.5;

/// The fade in progress: from an opacity to another, starting at a time.
#[derive(Clone, Copy, Debug, PartialEq)]
struct Fade {
    from: f32,
    to: f32,
    start: f64,
}

pub struct Chrome {
    /// The header's and the bar's opacity, bound with `live_opacity` (no rebuild while fading).
    pub opacity: Live<f32>,
    /// The progress line's opacity: the opposite of the chrome's.
    pub rest: Live<f32>,
    /// Whether the chrome takes clicks (opacity at or above `HIT`); the view reads it.
    pub hit: bool,
    /// The last pointer movement or key, on the caller's clock.
    pub active_at: f64,
    /// The pointer is in the top or bottom band of the reader pane.
    pub in_zone: bool,
    fade: Fade,
}

impl Default for Chrome {
    fn default() -> Self {
        Chrome { opacity: Live::new(1.0), rest: Live::new(0.0), hit: true, active_at: 0.0, in_zone: false, fade: Fade { from: 1.0, to: 1.0, start: 0.0 } }
    }
}

impl Chrome {
    /// The opacity at `now`.
    pub fn at(&self, now: f64) -> f32 {
        let Fade { from, to, start } = self.fade;
        if from == to { return to; }
        let (length, curve): (f64, fn(f64) -> f64) = if to > from { (SHOW, |t| cubic_bezier(0.23, 1.0, 0.32, 1.0, t)) } else { (HIDE, |t| cubic_bezier(0.25, 0.1, 0.25, 1.0, t)) };
        let t = ((now - start) / length).clamp(0.0, 1.0);
        if t >= 1.0 { return to; }
        from + (to - from) * curve(t) as f32
    }

    /// Where the fade is going: 1 shown, 0 hidden.
    pub fn target(&self) -> f32 { self.fade.to }

    /// Whether a fade is still running at `now`.
    pub fn fading(&self, now: f64) -> bool {
        let length = if self.fade.to > self.fade.from { SHOW } else { HIDE };
        self.fade.from != self.fade.to && now - self.fade.start < length
    }

    fn turn(&mut self, to: f32, now: f64) {
        if self.fade.to == to { return; }
        self.fade = Fade { from: self.at(now), to, start: now };
    }
}

/// What keeps the chrome up whatever the timer says: not playing, a panel or a capsule over the
/// reader, a scrub, a native menu or sheet (Swift's `chromeHeld`), the pointer in a band.
pub fn held(s: &Page) -> bool {
    let Some(r) = &s.model.reader else { return true };
    !r.playing
        || !r.loaded
        || r.contents.open
        || s.model.credits.is_some()
        || s.model.chrome_held
        || s.model.importing
        || r.notice.is_some()
        || (r.look == crate::model::Look::Page && !r.follows)
        || s.scrub.is_some()
        || s.chrome.in_zone
}

/// The pointer moved to (`x`, `y`): the chrome comes back and the timer starts again.
pub fn pointer_moved(s: &mut Page, x: f32, y: f32, now: f64) {
    let left = s.viewport.0 - s.pane.0;
    s.chrome.in_zone = x >= left && (y < TOP_ZONE || y >= s.viewport.1 - BOTTOM_ZONE);
    wake(s, now);
}

pub fn pointer_left(s: &mut Page) { s.chrome.in_zone = false; }

/// Any activity: the chrome shows (on its curve) and the timer starts again.
pub fn wake(s: &mut Page, now: f64) {
    s.chrome.active_at = now;
    s.chrome.turn(1.0, now);
}

/// A key: the chrome shows at once.
pub fn show_now(s: &mut Page, now: f64) {
    s.chrome.active_at = now;
    s.chrome.fade = Fade { from: 1.0, to: 1.0, start: now };
}

/// Hidden at once, as after the timer and the fade (the headless preview's resting scenes).
pub fn hide_now(s: &mut Page, now: f64) {
    s.chrome.active_at = now - IDLE;
    s.chrome.fade = Fade { from: 0.0, to: 0.0, start: now };
}

/// What `step` found.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Step {
    /// Whether the chrome started or stopped taking clicks: the view must be built again.
    pub rebuild: bool,
    /// A fade is running: keep the frames coming.
    pub animating: bool,
    /// When the timer runs out, on the caller's clock, if it is running.
    pub due: Option<f64>,
}

/// Once a frame: turns the fade when the timer ran out or something holds the chrome, and sets the
/// live opacities.
pub fn step(s: &mut Page, now: f64) -> Step {
    let held = held(s);
    if held {
        // Held counts as activity: the two seconds start when the hold ends.
        s.chrome.active_at = now;
        s.chrome.turn(1.0, now);
    } else if now - s.chrome.active_at >= IDLE {
        s.chrome.turn(0.0, now);
    }
    let opacity = s.chrome.at(now);
    s.chrome.opacity.set(opacity);
    s.chrome.rest.set(1.0 - opacity);
    let hit = opacity >= HIT;
    let rebuild = hit != s.chrome.hit;
    s.chrome.hit = hit;
    let due = (!held && s.chrome.target() > 0.0).then_some(s.chrome.active_at + IDLE);
    Step { rebuild, animating: s.chrome.fading(now), due }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_show_during_a_hide_turns_from_where_the_fade_is() {
        let mut c = Chrome::default();
        c.turn(0.0, 10.0);
        let mid = c.at(10.15);
        assert!(mid > 0.05 && mid < 0.95, "{mid}");
        c.turn(1.0, 10.15);
        assert!((c.at(10.15) - mid).abs() < 1e-6, "no jump when it turns");
        assert!(c.at(10.2) > mid);
        assert_eq!(c.at(10.15 + SHOW + 1e-6), 1.0);
    }

    #[test]
    fn the_fades_take_their_times() {
        let mut c = Chrome::default();
        c.turn(0.0, 0.0);
        assert!(c.fading(HIDE - 0.01) && !c.fading(HIDE + 1e-6));
        assert_eq!(c.at(HIDE), 0.0);
        c.turn(1.0, 1.0);
        assert!(c.fading(1.0 + SHOW - 0.01) && !c.fading(1.0 + SHOW + 1e-6));
        // The strong ease-out is most of the way there in the first third.
        assert!(c.at(1.0 + SHOW / 3.0) > 0.7);
    }
}
