//! The window headless: each control is clicked in a Rune runtime built the way a headless render
//! builds it (`App::headless_runtime`), and the events that would go to Swift are asserted exactly.

use rune::{App, AppSpec, Env, Runtime};

use crate::layout::{self, BAR_H};
use crate::page::{Out, Page};
use crate::{apply_model, fixtures, hand_scroll, page_hit, window};
use crate::events::*;

fn runtime_at(fixture: &str, size: (f32, f32)) -> Runtime<Page> {
    let model = fixtures::model(fixture, "/nonexistent/cover.png");
    let mut page = Page { follows: model.reader.as_ref().is_none_or(|r| r.follows), model, title_bar: (52.0, 78.0), ..Page::default() };
    page.set_viewport(size);
    let mut rt = App::new(AppSpec::new("Pocket Reader", size, Page::default, window::view)).init(move || page).headless_runtime(size, Env::new(false, 2.0));
    for _ in 0..4 { rt.frame(1.0 / 60.0); }
    rt
}

fn runtime(fixture: &str) -> Runtime<Page> { runtime_at(fixture, (1100.0, 700.0)) }

fn tick(rt: &mut Runtime<Page>) { for _ in 0..4 { rt.frame(1.0 / 60.0); } }

fn events(rt: &mut Runtime<Page>) -> Vec<Out> { std::mem::take(&mut rt.state.outbox) }

fn click(rt: &mut Runtime<Page>, key: &str) -> Vec<Out> {
    rt.click(key);
    events(rt)
}

fn rect(rt: &Runtime<Page>, key: &str) -> [f32; 4] { rt.presented(key).unwrap_or_else(|| panic!("{key} is not drawn")).0 }

fn point(x: f32, y: f32) -> i64 { layout::pack_point(x, y) }

#[test]
fn the_transport_sends_its_events() {
    let mut rt = runtime("reading");
    assert_eq!(click(&mut rt, "play"), vec![(5, 0, 0, None)]);
    assert_eq!(click(&mut rt, "back"), vec![(6, 0, 0, None)]);
    assert_eq!(click(&mut rt, "forward"), vec![(7, 0, 0, None)]);
    assert_eq!(click(&mut rt, "voice"), vec![(8, 0, 0, None)]);
}

#[test]
fn the_toolbar_and_the_empty_state_send_paste_and_open() {
    let mut rt = runtime("reading");
    assert_eq!(click(&mut rt, "paste"), vec![(3, 0, 0, None)]);
    assert_eq!(click(&mut rt, "open"), vec![(4, 0, 0, None)]);
    let mut rt = runtime("empty");
    assert_eq!(click(&mut rt, "empty-paste"), vec![(3, 0, 0, None)]);
    assert_eq!(click(&mut rt, "empty-open"), vec![(4, 0, 0, None)]);
}

#[test]
fn a_row_selects_by_id_and_a_right_click_asks_for_its_menu() {
    let mut rt = runtime("reading");
    assert_eq!(click(&mut rt, "row-B"), vec![(2, 0, 0, Some("B".into()))]);
    let r = rect(&rt, "row-C");
    let (x, y) = (r[0] + 20.0, r[1] + 20.0);
    rt.pointer_move(x, y);
    rt.secondary_down(x, y);
    rt.secondary_up(x, y);
    tick(&mut rt);
    assert_eq!(events(&mut rt), vec![(12, PR_MENU_ROW, point(x, y), Some("C".into()))]);
}

#[test]
fn the_menu_buttons_open_below_their_control() {
    let mut rt = runtime("reading");
    for (key, kind) in [("speed", PR_MENU_SPEED), ("show", PR_MENU_SHOW), ("options", PR_MENU_OPTIONS)] {
        let r = rect(&rt, key);
        assert_eq!(click(&mut rt, key), vec![(12, kind, point(r[0], r[1] + r[3] + 2.0), None)], "{key}");
    }
    for (key, kind) in [("back", PR_MENU_BACK), ("forward", PR_MENU_FORWARD)] {
        let r = rect(&rt, key);
        let (x, y) = (r[0] + 5.0, r[1] + 5.0);
        rt.pointer_move(x, y);
    rt.secondary_down(x, y);
        rt.secondary_up(x, y);
        tick(&mut rt);
        assert_eq!(events(&mut rt), vec![(12, kind, point(x, y), None)], "{key}");
    }
}

#[test]
fn contents_chapters_and_dismiss() {
    let mut rt = runtime("reading");
    assert_eq!(click(&mut rt, "contents"), vec![(13, 0, 0, None)]);
    assert_eq!(click(&mut rt, "page-label"), vec![(13, 0, 0, None)]);
    let mut rt = runtime("contents");
    assert_eq!(click(&mut rt, "chapter-3"), vec![(14, 3, 0, None)]);
    // A click beside the panel closes it.
    rt.pointer_move(200.0, 300.0);
    rt.pointer_down(200.0, 300.0);
    rt.pointer_up(200.0, 300.0);
    tick(&mut rt);
    assert_eq!(events(&mut rt), vec![(15, 0, 0, None)]);
}

#[test]
fn credits_close_with_done_or_a_click_outside() {
    let mut rt = runtime("credits");
    assert_eq!(click(&mut rt, "credits-done"), vec![(15, 0, 0, None)]);
    rt.pointer_move(5.0, 5.0);
    rt.pointer_down(5.0, 5.0);
    rt.pointer_up(5.0, 5.0);
    tick(&mut rt);
    assert_eq!(events(&mut rt), vec![(15, 0, 0, None)]);
}

#[test]
fn the_capsules_send_their_events() {
    let mut rt = runtime("scrolled");
    assert_eq!(click(&mut rt, "back-to-word"), vec![(11, 0, 0, None)]);
    let mut rt = runtime("notice");
    assert_eq!(click(&mut rt, "notice"), vec![(16, 0, 0, None)]);
    // With no notice and following, there is no capsule.
    let rt = runtime("reading");
    assert!(rt.presented("back-to-word").is_none() && rt.presented("notice").is_none());
}

#[test]
fn the_one_word_and_cover_views_toggle_play_on_a_click() {
    for fixture in ["word", "cover-paused"] {
        let mut rt = runtime(fixture);
        let key = if fixture == "word" { "word" } else { "cover" };
        assert_eq!(click(&mut rt, key), vec![(5, 0, 0, None)], "{fixture}");
    }
}

#[test]
fn the_scrubber_sends_the_place_while_dragging_and_on_release() {
    let mut rt = runtime("reading");
    let r = rect(&rt, "scrubber");
    let at = |f: f32| (r[0] + r[2] * f, r[1] + r[3] / 2.0);
    let (x, y) = at(0.25);
    rt.pointer_move(x, y);
    rt.pointer_down(x, y);
    let (x2, y2) = at(0.5);
    rt.pointer_move(x2, y2);
    rt.frame(1.0 / 60.0);
    rt.pointer_up(x2, y2);
    rt.frame(1.0 / 60.0);
    let got = events(&mut rt);
    assert!(got.iter().all(|e| e.0 == 9 && e.3.is_none()), "{got:?}");
    let last = got.last().unwrap();
    assert_eq!(last.2, 1, "the release goes there: {got:?}");
    assert!((last.1 - 500_000).abs() <= 2000, "{got:?}");
    assert!(got.iter().filter(|e| e.2 == 0).all(|e| e.1 >= 0 && e.1 <= 1_000_000));
    assert!(got.iter().any(|e| e.2 == 0), "it reports while dragging: {got:?}");
    assert!(rt.state.scrub.is_none());
}

#[test]
fn a_hand_scroll_over_the_page_stops_following_at_once_and_is_told_once() {
    let mut rt = runtime("reading");
    let s = &mut rt.state;
    hand_scroll(s, 100.0, 300.0, 0.0, 20.0); // the sidebar
    hand_scroll(s, 600.0, 700.0 - BAR_H / 2.0, 0.0, 20.0); // the control bar
    assert!(rt.state.follows);
    assert_eq!(events(&mut rt), vec![]);
    let s = &mut rt.state;
    hand_scroll(s, 600.0, 300.0, 0.0, 20.0);
    hand_scroll(s, 600.0, 300.0, 0.0, 20.0);
    assert!(!rt.state.follows, "the page stops following before Swift answers");
    assert_eq!(events(&mut rt), vec![(PR_EVENT_SCROLLED, 0, 0, None)]);
}

#[test]
fn the_page_follows_again_when_swift_says_so_and_not_on_a_stale_state() {
    let mut rt = runtime("reading");
    hand_scroll(&mut rt.state, 600.0, 300.0, 0.0, 20.0);
    // A state Swift built before it took the scroll in still says it follows: no change on its side.
    rt.update(|s, tx| apply_model(s, tx, fixtures::model("reading", "")));
    assert!(!rt.state.follows);
    // Swift's answer, then "Back to the Word".
    rt.update(|s, tx| apply_model(s, tx, fixtures::model("scrolled", "")));
    assert!(!rt.state.follows);
    rt.update(|s, tx| apply_model(s, tx, fixtures::model("reading", "")));
    assert!(rt.state.follows);
}

#[test]
fn the_pointer_leaving_mid_scrub_goes_there_and_ignores_the_rest_of_the_drag() {
    let mut rt = runtime("reading");
    let r = rect(&rt, "scrubber");
    let (x, y) = (r[0] + r[2] * 0.25, r[1] + r[3] / 2.0);
    rt.pointer_move(x, y);
    rt.pointer_down(x, y);
    rt.frame(1.0 / 60.0);
    events(&mut rt);
    window::end_scrub(&mut rt.state);
    let got = events(&mut rt);
    assert_eq!(got.len(), 1, "{got:?}");
    assert_eq!((got[0].0, got[0].2), (PR_EVENT_SCRUB, 1));
    assert!(rt.state.scrub.is_none());
    rt.pointer_up(x + 40.0, y);
    rt.frame(1.0 / 60.0);
    assert_eq!(events(&mut rt), vec![], "the release of an ended scrub sends nothing");
}

#[test]
fn only_the_page_text_takes_word_clicks() {
    let rt = runtime("reading");
    let s = &rt.state;
    assert!(page_hit(s, 600.0, 300.0));
    assert!(!page_hit(s, 100.0, 300.0), "sidebar");
    assert!(!page_hit(s, 600.0, 20.0), "header");
    assert!(!page_hit(s, 600.0, 700.0 - 10.0), "control bar");
    assert!(!page_hit(&runtime("contents").state, 600.0, 300.0), "contents open");
    assert!(!page_hit(&runtime("word").state, 600.0, 300.0), "one word");
    assert!(!page_hit(&runtime("empty").state, 600.0, 300.0), "no reader");
}

#[test]
fn the_control_bar_never_overlaps_at_720_900_and_1400() {
    for fixture in ["reading", "long"] {
        for (w, h, page_label, time_left) in [(720.0, 480.0, false, false), (900.0, 600.0, false, true), (1400.0, 800.0, true, true)] {
            let rt = runtime_at(fixture, (w, h));
            let pane_left = layout::sidebar_width(w);
            let mut shown: Vec<(&str, [f32; 4])> = Vec::new();
            for key in ["page-label", "voice", "back", "play", "forward", "show", "speed", "time-left"] {
                if let Some((r, _)) = rt.presented(key) { shown.push((key, r)); }
            }
            let has = |k: &str| shown.iter().any(|(n, _)| *n == k);
            for always in ["voice", "back", "play", "forward", "show", "speed"] {
                assert!(has(always), "{fixture} {w}: {always} is always shown");
            }
            if fixture == "reading" {
                assert_eq!((has("page-label"), has("time-left")), (page_label, time_left), "{fixture} {w}");
            }
            if has("page-label") { assert!(has("time-left"), "the page label drops before the time left ({fixture} {w})"); }
            for (i, (a, ra)) in shown.iter().enumerate() {
                assert!(ra[0] >= pane_left - 0.5 && ra[0] + ra[2] <= w + 0.5, "{fixture} {w}: {a} {ra:?} leaves the pane");
                for (b, rb) in &shown[i + 1..] {
                    let apart = ra[0] + ra[2] <= rb[0] + 0.5 || rb[0] + rb[2] <= ra[0] + 0.5 || ra[1] + ra[3] <= rb[1] || rb[1] + rb[3] <= ra[1];
                    assert!(apart, "{fixture} {w}: {a} {ra:?} overlaps {b} {rb:?}");
                }
            }
        }
    }
}

#[test]
fn every_fixture_builds_at_the_smallest_window() {
    for name in fixtures::NAMES {
        let mut rt = runtime_at(name, (720.0, 480.0));
        rt.frame(1.0 / 60.0);
        assert!(rt.presented("window").is_some(), "{name}");
    }
}

#[test]
fn the_window_settles() {
    let mut rt = runtime("reading");
    let mut last = rt.frame(1.0 / 60.0);
    for _ in 0..200 { last = rt.frame(1.0 / 60.0); }
    eprintln!("{last:?}");
    assert!(!format!("{last:?}").contains("animating: true") , "{last:?}");
}
