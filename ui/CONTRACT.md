# The window contract (Swift ↔ Blood)

Blood draws the whole content of the library window. Swift owns the window, the state and the logic.
The C interface is `c/include/pocket_reader_ui.h`; this file describes the JSON of `pr_ui_set_state`.

## Who does what

| Blood (ui/src) | Swift (Sources/PocketReader) |
|---|---|
| Sidebar: the Library row (the home view), rows with cover, title, author, detail; a grey selection; "No texts"; Paste and Open File… in a bar at its bottom | The `NSWindow`, its title (for ⌘-Tab, Mission Control, VoiceOver), the traffic lights, an empty unified toolbar that makes the title bar as tall as the header |
| The sidebar toggle, the first control of the header (always there), the sidebar's slide | Whether the sidebar shows (`sidebarShown`, UserDefaults "sidebarShown"), ⌃⌘S, View > Show/Hide Sidebar |
| Focus while listening: the timer, the fades, the page number that stays, the zones | `chromeHeld` (menu, panel, sheet, window not key) and `pr_ui_show_chrome` on every key |
| Home view (no text selected): Books (the book you are in, lying on the page with Play, and the shelf), Articles (the queue, the filters, the posters), Stats (today, the heatmap, the history, the totals); the empty state when there are no texts | `NSOpenPanel`, the drop destination, the refusal and delete `NSAlert` sheets; every number and label of the statistics |
| Library header: the sync button | The sync sheet (SwiftUI), on PR_EVENT_SYNC |
| Reader header: title, subtitle, Contents button | Native `NSMenu`s for PR_MENU_* (row, chapter) at the given point |
| Reading panel: its menu, the options, tabs, page colours, its slide | Which section is open, every label, what each option does (`ReadingPanel.swift`) |
| Page (headings, lists, quotes, code, emphasis, note marks, pictures), One Word, Cover views | The note's popover (`NSPopover`) and the large picture (Quick Look), on PR_EVENT_NOTE and PR_EVENT_FIGURE; the picture files |
| | Every keyboard shortcut (Space, ←, →, ⌘[, ⌘], M, ⌘+, ⌘−, ⌘1–3, ⌘T, ⌘V, ⌘O, Delete, Esc) |
| Notice capsule and "Back to the Word" capsule | `Books`, `Reader`, `Library`, `BookSpeaker`, media keys, Now Playing |
| Control bar: scrubber, page label, speed, time left, voice, back, play, forward, the reading panel's button | Formatting every label (strings arrive ready to show) |
| Contents panel (overlay, anchored under the Contents button) and the Credits overlay | Sending state and the word; acting on events |
| Importing overlay and the drop highlight | |

Blood keeps only view state that Swift never needs: hover, pressed, scroll offsets, the scrub thumb
while dragging, animations. Every label is a ready string from Swift; Blood does no formatting.

## Layout rules (fix the #17 problems)

- The window's minimum content size is 720 × 480. The sidebar is 260 pt wide (220 below 860 pt window
  width). The control bar is one column, at most 560 pt wide and centred: the scrubber, then the page
  label, the speed and the time left, then the voice, back, play, forward and the reading panel's
  button. All of them show at every width. Check at 720, 900 and 1400 pt wide.
- The reading panel stands in the same column and takes the bar's place. The page fades out above it
  (130 pt), and at least 110 pt of the page always shows: in a low window the options scroll.
- No lines and no blur around the page: the text fades into the page's colour under the header and
  the bar.
- The text column is at most 660 pt wide, centred. Readable in light, dark and high contrast.
- The title bar is as tall as the header (Swift's empty unified toolbar), so the traffic lights and
  the header's controls share one middle line.
- No accent colour in the chrome: the selection is a grey fill. The only colour is the spoken word.
- With the sidebar hidden the reader takes the whole width (the column still at most 660 pt,
  centred), the header starts right of the traffic lights, with the sidebar toggle first. The toggle's click slides the sidebar (200 ms ease-out, none with Reduce Motion); ⌃⌘S and
  the View menu switch it at once.

## Focus while listening

While `reader.playing`, after 2.0 s with no pointer movement over the window and no key, the reader
header and the control bar fade out (opacity only, 300 ms `ease`). Only the page number stays, small,
where the text fades out at the foot of the page.

- They come back on any pointer movement over the window (150 ms, `cubic-bezier(0.23, 1, 0.32, 1)`)
  and on any key (at once: Swift calls `pr_ui_show_chrome` from keyDown before acting on the key). A
  show during a hide turns from the current opacity.
- They never hide while: not playing, the text is loading, the reading panel, the contents or the credits
  are open, the scrubber is dragged, "Back to the Word" or a notice shows, the importing overlay shows,
  `chromeHeld` is true, or the pointer stays in the top 52 pt or bottom 144 pt of the reader pane. The
  2 s start again when the hold ends. Reduce Motion keeps the fade (it is opacity only).
- Below 50 % opacity they take no clicks: a click where the bar was goes to the page (a word).
  Space and the media keys are Swift's and keep working.

## State JSON

```json
{
  "items": [
    { "id": "UUID", "title": "Pride and Prejudice", "author": "Jane Austen", "detail": "12% · 5 h 10 min left",
      "cover": "/abs/path/cover.jpg", "progress": 0.12, "hue": 0.31, "article": false, "shown": true,
      "publisher": "", "number": "", "line": "", "picture": null }
  ],
  "selection": "UUID",
  "importing": false,
  "dropTarget": false,
  "empty": { "title": "Nothing to read yet", "body": "Paste a text, or open a PDF, EPUB, text or Markdown file. You can also drop a file here." },
  "reader": {
    "title": "Pride and Prejudice",
    "subtitle": "Chapter 3",
    "loaded": true,
    "look": "page",
    "playing": false,
    "loading": false,
    "follows": true,
    "voiceOn": true,
    "progress": 0.12,
    "pageLabel": "Page 58 of 489",
    "timeLeft": "5 h 10 min left",
    "speed": "1.5×",
    "word": "Elizabeth",
    "before": "Eli",
    "letter": "z",
    "after": "abeth",
    "cover": "/abs/path/cover.jpg",
    "notice": null,
    "hasPreviousChapter": true,
    "hasNextChapter": true,
    "missingImages": false,
    "fetchingImages": false,
    "contents": {
      "open": false,
      "numbers": [ { "value": "58", "label": "of 489 pages" }, { "value": "12", "label": "read today" }, { "value": "40", "label": "pages an hour" } ],
      "chapters": [ { "title": "Chapter 1", "page": "3", "level": 0, "current": false } ],
      "empty": "No chapters in this text."
    },
    "panel": {
      "section": 4, "title": "Text",
      "entries": [ { "value": "Page", "label": "Show" } ],
      "tabs": [], "tab": 0, "line": "",
      "groups": [ { "title": "Font", "options": [ { "label": "Charter", "chosen": true, "mark": null, "font": "charter" } ] } ],
      "status": "", "action": false,
      "themes": ["Auto", "Light", "Paper", "Dark"], "theme": 0
    }
  },
  "home": {
    "section": "books",
    "counts": ["Reading 1", "Up next 3", "Finished 2"],
    "filters": ["All", "Unread", "Reading", "Finished"], "filter": 0,
    "queue": [ { "id": "UUID", "host": "example.com", "note": "Importing article…", "failed": false } ],
    "queueLine": null,
    "empty": null,
    "stats": {
      "minutes": "12", "minutesLabel": "min today",
      "facts": [ { "value": "8", "label": "Pages today" } ],
      "empty": null,
      "heat": [0, 1, 4, 5], "today": 2, "picked": -1, "dayLine": "Click a day",
      "periods": ["Week", "Month", "Year"], "period": 0, "canBack": true, "canForward": false,
      "range": "21–27 Dec 2026", "line": "Daily average · 9 min", "dots": true,
      "bars": [ { "letter": "M", "minutes": 12, "current": true, "picked": false } ],
      "totals": [], "texts": [], "textsEmpty": "", "all": []
    }
  },
  "stage": "/abs/path/Resources/Stage",
  "credits": null,
  "sidebarShown": true,
  "sync": "off",
  "chromeHeld": false
}
```

- `author`, `cover`, `selection`, `reader`, `notice`, `credits` may be null. `cover` null: Blood draws a
  plain cover with the title (as `CoverView` does for a text without one). Covers are JPEG or PNG files.
- An item with `article` true is a poster in Articles (`publisher`, `number`, `line`, `picture`, the
  article's first picture); everything else is a book. `shown`: it passes the filter. `hue` (0 to 1, the
  same for the same title) colours a poster and a book without a cover.
- `home` null: the library is empty and `empty` shows. `home.empty`: what a section with nothing in it
  says. `queueLine`: what Books and Stats say of the articles on their way in.
- `stats.heat`: the days week by week, 0 nothing, 1 to 4 more, 5 not come yet. `dots`: a week is drawn as
  dots of five minutes; a month and a year as bars.
- `stage`: the folder of the baked layers (`Cloth.png`, `Cover.png`, …) of the book that lies on the page.
- `reader.missingImages`: the header offers to fetch an article's missing pictures again.
- `look`: "page" | "word" | "cover". `before`, `letter`, `after`: `word` split at its focus letter by
  Swift (`Words.focusIndex`); Blood only measures them.
- `follows`: whether the page keeps the word on the reading line, the one source of truth. A hand
  scroll stops the page following at once and sends PR_EVENT_SCROLLED once; Swift answers `false`.
  When Swift turns it back on ("Back to the Word", another book), the page glides back.
- `reader.loaded` false: the text is still opening; show nothing in the text area.
- `reader.panel` null: the reading panel is closed. `section`: 0 its menu, which shows `entries`; 1 show, 2 voice,
  3 speed or pace, 4 text: `title`, `tabs`, `line`, `groups` and `status`. `mark`: "download" (it downloads when
  chosen) or "busy". `font`: the typeface the label is written in (`PageFont`), or null. `action`: a click on `status`
  sends PR_EVENT_PANEL_STATUS.
- `sidebarShown`: whether the sidebar shows (missing: true). Swift flips it on
  `PR_EVENT_TOGGLE_SIDEBAR`, ⌃⌘S and View > Show/Hide Sidebar, and keeps it in UserDefaults.
- `sync`: the sync button at the right of the library's header: "off", "on", or "alert" when it needs a look. null: no button.
- `chromeHeld`: a native menu, the open panel or a sheet is up, or the window is not key: the reader's
  header and control bar stay (missing: false).
- `credits`: the credits text (plain, paragraphs separated by blank lines) while the overlay is open.
- The page text, its structure, its look and the word being read come through `pr_page_*`, not this JSON.
- Unknown keys are ignored; Swift may add keys without breaking Blood.

## Structure JSON (`pr_page_set_structure`)

Sent once after the text. A paragraph's number is `row`; `at` and `len` are UTF-16 units in it. Each list
is in the order of the text.

```json
{
  "blocks": [ { "row": 0, "role": "heading", "level": 1, "quote": 0, "continued": false },
              { "row": 3, "role": "item", "level": 1, "marker": "2.", "quote": 0, "continued": false } ],
  "runs": [ { "row": 1, "at": 4, "len": 5, "style": 3 } ],
  "notes": [ { "row": 1, "at": 9, "label": "1" } ],
  "figures": [ { "row": 2, "w": 640, "h": 480, "path": "/abs/path/1.jpg", "ready": false } ]
}
```

- `role`: "body" | "heading" (`level` 1 to 4) | "item" (`level` 1 to 3, `marker`) | "code" | "mono" (code
  whose spaces matter) | "caption". `quote`: how many quotes it is in. A paragraph without a block is body text.
- `style` adds up 1 italic, 2 bold, 4 code, 8 raised, 16 lowered.
- A picture stands above paragraph `row`, or below the last one. When one that is not `ready` comes near the
  screen, Blood sends PR_EVENT_FIGURE_SHOWN once and Swift answers with `pr_page_figure`. Only pictures near
  the screen are loaded.

## Colours

The window and the Auto page are paper (232, 232, 229) in light and (17, 17, 17) in dark, as on the iPhone; the
sidebar is the same, one shade off. There are two sets: `pr_ui_set_colors` for the window (sidebar, library, panels) and the colours of
`pr_page_set_style` for the reader (its page, header and bar), so that a paper or dark page can stand in a
light window.

## VoiceOver

Blood keeps its own accessibility tree to itself; Swift exposes the main controls as
`NSAccessibilityElement`s. Their frames come from `pr_ui_rect` (where each control was drawn in the
last frame, by its key: `sidebar-toggle`, `paste`, `open`, `row-<id>`, `contents`, `voice`, `back`, `play`,
`forward`, `speed`, `panel`; the rest, such as `section-articles` and `tile-<id>`, are listed at `pr_ui_rect` in the header); a control that was not drawn is left out.
