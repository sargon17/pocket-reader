//! The event and menu kinds of `c/include/pocket_reader_ui.h`.

/// A click on a word of the page: `a` is its UTF-16 offset in the book's text.
pub const PR_EVENT_WORD_CLICKED: u32 = 1;
pub const PR_EVENT_SELECT: u32 = 2;
pub const PR_EVENT_PASTE: u32 = 3;
pub const PR_EVENT_OPEN_FILE: u32 = 4;
pub const PR_EVENT_TOGGLE_PLAY: u32 = 5;
pub const PR_EVENT_BACK: u32 = 6;
pub const PR_EVENT_FORWARD: u32 = 7;
pub const PR_EVENT_VOICE: u32 = 8;
pub const PR_EVENT_SCRUB: u32 = 9;
pub const PR_EVENT_SCROLLED: u32 = 10;
pub const PR_EVENT_BACK_TO_WORD: u32 = 11;
pub const PR_EVENT_MENU: u32 = 12;
pub const PR_EVENT_CONTENTS: u32 = 13;
pub const PR_EVENT_CHAPTER: u32 = 14;
pub const PR_EVENT_DISMISS: u32 = 15;
pub const PR_EVENT_DISMISS_NOTICE: u32 = 16;
/// The sidebar toggle in the toolbar: Swift flips `sidebarShown`.
pub const PR_EVENT_TOGGLE_SIDEBAR: u32 = 17;
/// The Library row in the sidebar: Swift clears the selection, and the home view shows.
pub const PR_EVENT_HOME: u32 = 18;
/// Play on the home view's Continue card: text = the item id. Swift opens it and plays.
pub const PR_EVENT_PLAY_ITEM: u32 = 19;

pub const PR_MENU_SPEED: i64 = 1;
pub const PR_MENU_SHOW: i64 = 2;
pub const PR_MENU_OPTIONS: i64 = 3;
pub const PR_MENU_ROW: i64 = 4;
pub const PR_MENU_BACK: i64 = 5;
pub const PR_MENU_FORWARD: i64 = 6;
