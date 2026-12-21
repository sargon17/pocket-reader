//! Fixture states for the tests and the headless preview: one base state (`fixture.json`, the
//! JSON of `pr_ui_set_state` while a book is open on its page) and, per fixture, a small JSON merge
//! patch (RFC 7386: an object merges, `null` removes the key) on top of it. `@COVER@` stands for a
//! cover file's path.

use serde_json::{Value, json};

use crate::model::Model;

const BASE: &str = include_str!("fixture.json");

/// The fixtures by name, and what each changes in the base.
fn patches() -> Vec<(&'static str, Value)> {
    let credits = format!(
        "Voices by the Kokoro project, licensed under Apache 2.0.\n\nSpeech engine built on ONNX Runtime and espeak-ng.\n\n\
         Covers and text belong to their authors.\n\n{}",
        "More credits and notices. ".repeat(30)
    );
    vec![
        ("reading", json!({})),
        ("playing", json!({ "reader": { "playing": true } })),
        // Playing with the header and the bar faded out (the preview hides them for the "rest" scenes).
        ("rest", json!({ "reader": { "playing": true } })),
        ("rest-nosidebar", json!({ "sidebarShown": false, "reader": { "playing": true } })),
        ("nosidebar", json!({ "sidebarShown": false })),
        ("scrolled", json!({ "reader": { "follows": false } })),
        ("loading", json!({ "reader": { "loaded": false, "loading": true } })),
        ("notice", json!({ "reader": { "notice": "This voice isn’t installed. Pick another one in Options." } })),
        ("word", json!({ "reader": { "look": "word", "playing": true } })),
        ("longword", json!({ "reader": { "look": "word", "word": "incomprehensibilities", "before": "incom", "letter": "p", "after": "rehensibilities" } })),
        ("cover-paused", json!({ "reader": { "look": "cover" } })),
        ("cover-playing", json!({ "reader": { "look": "cover", "playing": true } })),
        ("cover-plain", json!({ "reader": { "look": "cover", "playing": true, "cover": null,
            "title": "The Extraordinarily Long Title of a Treatise on the Natural History of Everything" } })),
        ("contents", json!({ "reader": { "contents": { "open": true } } })),
        ("contents-empty", json!({ "reader": { "contents": { "open": true, "chapters": [] } } })),
        ("long", json!({ "selection": "B", "reader": {
            "title": "The Extraordinarily Long Title of a Treatise on the Natural History of Everything Under the Sun and Moon",
            "subtitle": "An Exceedingly Long Chapter Name That Goes On and On",
            "pageLabel": "Page 5,058 of 12,489", "timeLeft": "12 h 10 min left", "speed": "1.25×", "cover": null } })),
        ("credits", json!({ "credits": credits })),
        ("drop", json!({ "dropTarget": true })),
        ("importing", json!({ "importing": true })),
        ("home", json!({ "selection": null, "reader": null })),
        ("home-nosidebar", json!({ "selection": null, "reader": null, "sidebarShown": false })),
        ("empty", json!({ "items": [], "selection": null, "reader": null })),
    ]
}

/// Every fixture's name.
pub fn names() -> Vec<&'static str> { patches().into_iter().map(|(name, _)| name).collect() }

/// RFC 7386 JSON merge patch.
fn merge(target: &mut Value, patch: &Value) {
    let Value::Object(patch) = patch else { return *target = patch.clone() };
    if !target.is_object() { *target = json!({}); }
    let Value::Object(target) = target else { unreachable!() };
    for (key, value) in patch {
        if value.is_null() {
            target.remove(key);
        } else {
            merge(target.entry(key.clone()).or_insert(Value::Null), value);
        }
    }
}

/// The JSON of the fixture `name`, with `cover` everywhere `@COVER@` stood.
pub fn json(name: &str, cover: &str) -> String {
    let patch = patches().into_iter().find(|(n, _)| *n == name).map(|(_, p)| p).unwrap_or_else(|| panic!("no fixture {name}; there are {:?}", names()));
    let mut state: Value = serde_json::from_str(BASE).expect("the base fixture parses");
    merge(&mut state, &patch);
    state.to_string().replace("@COVER@", cover)
}

/// The fixture `name`, with `cover` as the cover file everywhere `@COVER@` stood.
pub fn model(name: &str, cover: &str) -> Model {
    Model::parse(json(name, cover).as_bytes()).expect("a fixture parses")
}
