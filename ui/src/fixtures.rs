//! Fixture states for the headless preview and the tests: the JSON of `pr_ui_set_state`, in
//! `preview/states/`. `@COVER@` in them is a cover file's path.

use crate::model::Model;

pub const NAMES: &[&str] = &["contents", "contents-empty", "cover-paused", "cover-plain", "cover-playing", "credits", "drop", "empty", "importing", "loading", "long", "longword", "notice", "pick", "playing", "reading", "scrolled", "word"];

pub fn json(name: &str) -> &'static str {
    match name {
        "contents" => include_str!("../preview/states/contents.json"),
        "contents-empty" => include_str!("../preview/states/contents-empty.json"),
        "cover-paused" => include_str!("../preview/states/cover-paused.json"),
        "cover-plain" => include_str!("../preview/states/cover-plain.json"),
        "cover-playing" => include_str!("../preview/states/cover-playing.json"),
        "credits" => include_str!("../preview/states/credits.json"),
        "drop" => include_str!("../preview/states/drop.json"),
        "empty" => include_str!("../preview/states/empty.json"),
        "importing" => include_str!("../preview/states/importing.json"),
        "loading" => include_str!("../preview/states/loading.json"),
        "long" => include_str!("../preview/states/long.json"),
        "longword" => include_str!("../preview/states/longword.json"),
        "notice" => include_str!("../preview/states/notice.json"),
        "pick" => include_str!("../preview/states/pick.json"),
        "playing" => include_str!("../preview/states/playing.json"),
        "reading" => include_str!("../preview/states/reading.json"),
        "scrolled" => include_str!("../preview/states/scrolled.json"),
        "word" => include_str!("../preview/states/word.json"),
        other => panic!("no fixture {other}; there are {NAMES:?}"),
    }
}

/// The fixture `name`, with `cover` as the cover file everywhere `@COVER@` stood.
pub fn model(name: &str, cover: &str) -> Model {
    Model::parse(json(name).replace("@COVER@", cover).as_bytes()).expect("a fixture parses")
}
