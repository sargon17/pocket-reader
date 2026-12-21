//! The window's glyphs, drawn as small vector icons in the colour of the text around them (SVG
//! `currentColor`). Rune has no SF Symbols; these keep their weight: a 1.7 pt line on a 24 pt grid.

use rune::Icon;

macro_rules! glyph {
    ($name:ident, $body:expr) => {
        pub static $name: Icon = Icon { name: stringify!($name), view: 24.0, body: $body };
    };
}


glyph!(PLAY, r#"<path d="M7.5 4.8v14.4a.8.8 0 0 0 1.2.7l11.4-7.2a.8.8 0 0 0 0-1.4L8.7 4.1a.8.8 0 0 0-1.2.7z" fill="currentColor"/>"#);
glyph!(PAUSE, r#"<rect x="6" y="4.5" width="4.2" height="15" rx="1.3" fill="currentColor"/><rect x="13.8" y="4.5" width="4.2" height="15" rx="1.3" fill="currentColor"/>"#);
glyph!(BACK, r#"<rect x="4.6" y="5" width="2.4" height="14" rx="1.2" fill="currentColor"/><path d="M19.4 6.2v11.6a.7.7 0 0 1-1.1.6L9.4 12.6a.7.7 0 0 1 0-1.2l8.9-5.8a.7.7 0 0 1 1.1.6z" fill="currentColor"/>"#);
glyph!(FORWARD, r#"<rect x="17" y="5" width="2.4" height="14" rx="1.2" fill="currentColor"/><path d="M4.6 6.2v11.6a.7.7 0 0 0 1.1.6l8.9-5.8a.7.7 0 0 0 0-1.2L5.7 5.6a.7.7 0 0 0-1.1.6z" fill="currentColor"/>"#);
glyph!(SPEAKER_ON, r#"<path d="M4 9.6v4.8h3.4l4.6 3.8V5.8L7.4 9.6z" fill="currentColor"/><path d="M15.2 9.2a4 4 0 0 1 0 5.6M17.6 6.8a7.4 7.4 0 0 1 0 10.4" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/>"#);
glyph!(SPEAKER_OFF, r#"<path d="M4 9.6v4.8h3.4l4.6 3.8V5.8L7.4 9.6z" fill="currentColor"/><path d="M15.4 9.6l5 4.8M20.4 9.6l-5 4.8" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/>"#);
glyph!(LOOK_PAGE, r#"<path d="M5 6.5h14M5 10.5h14M5 14.5h14M5 18.5h8.5" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>"#);
glyph!(LOOK_WORD, r#"<path d="M5.2 18.5L12 5l6.8 13.5M8.2 13.6h7.6" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>"#);
glyph!(LOOK_COVER, r#"<rect x="5.8" y="3.8" width="12.4" height="16.4" rx="2.2" fill="none" stroke="currentColor" stroke-width="1.7"/><path d="M9.4 4v16" fill="none" stroke="currentColor" stroke-width="1.7"/>"#);
glyph!(CONTENTS, r#"<path d="M9.5 6.5H20M9.5 12H20M9.5 17.5H20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/><circle cx="4.6" cy="6.5" r="1.3" fill="currentColor"/><circle cx="4.6" cy="12" r="1.3" fill="currentColor"/><circle cx="4.6" cy="17.5" r="1.3" fill="currentColor"/>"#);
glyph!(OPTIONS, r#"<circle cx="12" cy="12" r="8.6" fill="none" stroke="currentColor" stroke-width="1.7"/><circle cx="7.9" cy="12" r="1.15" fill="currentColor"/><circle cx="12" cy="12" r="1.15" fill="currentColor"/><circle cx="16.1" cy="12" r="1.15" fill="currentColor"/>"#);
glyph!(PASTE, r#"<rect x="5" y="5" width="14" height="16" rx="2.6" fill="none" stroke="currentColor" stroke-width="1.7"/><rect x="8.6" y="2.8" width="6.8" height="4.4" rx="1.6" fill="none" stroke="currentColor" stroke-width="1.7"/>"#);
glyph!(PLUS, r#"<path d="M12 5v14M5 12h14" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round"/>"#);
glyph!(BOOKMARK, r#"<path d="M7 3.8h10a1 1 0 0 1 1 1V20.4l-6-4.4-6 4.4V4.8a1 1 0 0 1 1-1z" fill="currentColor"/>"#);
glyph!(TO_WORD, r#"<path d="M4.5 12h13M12.5 6.2L18.5 12l-6 5.8" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"/>"#);
glyph!(WAVEFORM, r#"<path d="M4 10v4M8 6.5v11M12 3.5v17M16 7.5v9M20 10v4" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>"#);
glyph!(SPINNER, r#"<path d="M12 3.4a8.6 8.6 0 1 1-8.6 8.6" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"/>"#);
glyph!(TEXT_COVER, r#"<path d="M5 7h14M5 12h14M5 17h9" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round"/>"#);
// SF Symbols' "sidebar.left": a rounded window with a pane on its left.
glyph!(SIDEBAR, r#"<rect x="3.2" y="4.6" width="17.6" height="14.8" rx="3" fill="none" stroke="currentColor" stroke-width="1.7"/><path d="M9.4 5v14" fill="none" stroke="currentColor" stroke-width="1.7"/><path d="M5.6 8.4h1.6M5.6 11h1.6" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/>"#);
glyph!(BOOKS, r#"<rect x="3.6" y="4.4" width="4.4" height="15.2" rx="1.1" fill="none" stroke="currentColor" stroke-width="1.7"/><rect x="9.6" y="4.4" width="4.4" height="15.2" rx="1.1" fill="none" stroke="currentColor" stroke-width="1.7"/><path d="M15.9 6.3l3.6-1 3.4 13.5-3.6 1z" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linejoin="round"/>"#);
