//! The window's state as Swift sends it (`pr_ui_set_state`, ui/CONTRACT.md). Unknown keys are
//! ignored; every key but the arrays may be missing or null.

use serde::Deserialize;

#[derive(Clone, Debug, Deserialize, PartialEq)]
#[serde(default)]
pub struct Model {
    pub items: Vec<Item>,
    pub selection: Option<String>,
    pub importing: bool,
    #[serde(rename = "dropTarget")]
    pub drop_target: bool,
    pub empty: Empty,
    pub reader: Option<Reader>,
    pub credits: Option<String>,
    /// Whether the sidebar shows (Swift keeps it in UserDefaults). Missing: shown.
    #[serde(rename = "sidebarShown")]
    pub sidebar_shown: bool,
    /// A native menu, the open panel or a sheet is up, or the window is not key: the reader's
    /// chrome stays (chrome.rs).
    #[serde(rename = "chromeHeld")]
    pub chrome_held: bool,
}

impl Default for Model {
    fn default() -> Self {
        Model {
            items: Vec::new(),
            selection: None,
            importing: false,
            drop_target: false,
            empty: Empty::default(),
            reader: None,
            credits: None,
            sidebar_shown: true,
            chrome_held: false,
        }
    }
}

#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
#[serde(default)]
pub struct Item {
    pub id: String,
    pub title: String,
    pub author: Option<String>,
    pub detail: String,
    pub cover: Option<String>,
    /// How far, 0 to 1 (the home view's Continue card).
    pub progress: f64,
}

#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
#[serde(default)]
pub struct Empty {
    pub title: String,
    pub body: String,
}

#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Look {
    #[default]
    Page,
    Word,
    Cover,
}

#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
#[serde(default)]
pub struct Reader {
    pub title: String,
    pub subtitle: String,
    pub loaded: bool,
    pub look: Look,
    pub playing: bool,
    pub loading: bool,
    pub follows: bool,
    #[serde(rename = "voiceOn")]
    pub voice_on: bool,
    pub progress: f64,
    #[serde(rename = "pageLabel")]
    pub page_label: String,
    #[serde(rename = "timeLeft")]
    pub time_left: String,
    pub speed: String,
    pub word: String,
    /// The word split at its focus letter by Swift: the letters before it, it, and after it.
    pub before: String,
    pub letter: String,
    pub after: String,
    pub cover: Option<String>,
    pub notice: Option<String>,
    #[serde(rename = "hasPreviousChapter")]
    pub has_previous_chapter: bool,
    #[serde(rename = "hasNextChapter")]
    pub has_next_chapter: bool,
    pub contents: Contents,
}

#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
#[serde(default)]
pub struct Contents {
    pub open: bool,
    pub numbers: Vec<Number>,
    pub chapters: Vec<Chapter>,
    pub empty: String,
}

#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
#[serde(default)]
pub struct Number {
    pub value: String,
    pub label: String,
}

#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
#[serde(default)]
pub struct Chapter {
    pub title: String,
    pub page: String,
    pub level: u32,
    pub current: bool,
}

impl Model {
    pub fn parse(json: &[u8]) -> Result<Model, serde_json::Error> { serde_json::from_slice(json) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_contract_example_parses() {
        let json = r#"{"items":[{"id":"A","title":"Pride and Prejudice","author":null,"detail":"12%","cover":null}],
          "selection":"A","importing":false,"dropTarget":true,"future":1,
          "empty":{"title":"Nothing","body":"Paste"},
          "reader":{"title":"P","subtitle":"Chapter 3","loaded":true,"look":"word","playing":true,"progress":0.12,
            "pageLabel":"Page 58 of 489","timeLeft":"5 h","speed":"1.5×","word":"Elizabeth","before":"Eli","letter":"z","after":"abeth","cover":null,"notice":null,
            "hasPreviousChapter":true,"hasNextChapter":false,"voiceOn":true,"follows":true,"loading":false,
            "contents":{"open":true,"numbers":[{"value":"58","label":"of 489 pages"}],
              "chapters":[{"title":"Chapter 1","page":"3","level":1,"current":true}],"empty":"None"}},
          "credits":null}"#;
        let m = Model::parse(json.as_bytes()).unwrap();
        assert_eq!(m.items.len(), 1);
        assert!(m.items[0].author.is_none() && m.items[0].cover.is_none());
        assert!(m.drop_target);
        let r = m.reader.unwrap();
        assert_eq!(r.look, Look::Word);
        assert_eq!((r.before.as_str(), r.letter.as_str(), r.after.as_str()), ("Eli", "z", "abeth"));
        assert!(r.has_previous_chapter && !r.has_next_chapter);
        assert_eq!(r.contents.chapters[0].level, 1);
        assert!(r.notice.is_none());
    }

    #[test]
    fn missing_keys_fall_back_and_garbage_is_an_error() {
        let m = Model::parse(b"{}").unwrap();
        assert!(m.items.is_empty() && m.reader.is_none() && m.selection.is_none());
        assert!(m.sidebar_shown && !m.chrome_held, "the sidebar shows and nothing holds the chrome by default");
        let m = Model::parse(br#"{"sidebarShown":false,"chromeHeld":true}"#).unwrap();
        assert!(!m.sidebar_shown && m.chrome_held);
        assert!(Model::parse(b"{not json").is_err());
    }
}
