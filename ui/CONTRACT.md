# The window contract (Swift ↔ Blood)

Blood draws the whole content of the library window. Swift owns the window, the state and the logic.
The C interface is `c/include/pocket_reader_ui.h`; this file describes the JSON of `pr_ui_set_state`.

## Who does what

| Blood (ui/src) | Swift (Sources/PocketReader) |
|---|---|
| Sidebar: the Library row (the home view), rows with cover, title, author, detail; a grey selection; "No texts"; Paste and Open File… in a bar at its bottom | The `NSWindow`, its title (for ⌘-Tab, Mission Control, VoiceOver), the traffic lights, an empty unified toolbar that makes the title bar as tall as the header |
| The sidebar toggle, the first control of the header (always there), the sidebar's slide | Whether the sidebar shows (`sidebarShown`, UserDefaults "sidebarShown"), ⌃⌘S, View > Show/Hide Sidebar |
| Focus while listening: the timer, the fades, the progress line, the zones | `chromeHeld` (menu, panel, sheet, window not key) and `pr_ui_show_chrome` on every key |
| Home view (no text selected): the Continue card (the first item started and not finished, with Play) and the shelf of covers; the empty state when there are no texts | `NSOpenPanel`, the drop destination, the refusal and delete `NSAlert` sheets |
| Reader header: title, subtitle, Contents and Options buttons | Native `NSMenu`s for PR_MENU_* (speed, show, options, row, chapter) at the given point |
| Page (as in the spike), One Word, Cover views | Every keyboard shortcut (Space, ←, →, ⌘[, ⌘], M, ⌘+, ⌘−, ⌘1–3, ⌘T, ⌘V, ⌘O, Delete, Esc) |
| Notice capsule and "Back to the Word" capsule | `Books`, `Reader`, `Library`, `BookSpeaker`, media keys, Now Playing |
| Control bar: scrubber, page label, voice, back, play, forward, show, speed, time left | Formatting every label (strings arrive ready to show) |
| Contents panel (overlay, anchored under the Contents button) and the Credits overlay | Sending state and the word; acting on events |
| Importing overlay and the drop highlight | |

Blood keeps only view state that Swift never needs: hover, pressed, scroll offsets, the scrub thumb
while dragging, animations. Every label is a ready string from Swift; Blood does no formatting.

## Layout rules (fix the #17 problems)

- The window's minimum content size is 720 × 480. The sidebar is 260 pt wide (220 below 860 pt window
  width). At every width the control bar never overlaps: from narrow to wide, drop in this order the
  page label, then the time left; the transport (voice, back, play, forward, show) and the speed
  always show. Check at 720, 900 and 1400 pt wide.
- The text column is at most 660 pt wide, centred. Readable in light, dark and high contrast.
- The title bar is as tall as the header (Swift's empty unified toolbar), so the traffic lights and
  the header's controls share one middle line.
- No accent colour in the chrome: the selection is a grey fill. The only colour is the spoken word.
- With the sidebar hidden the reader takes the whole width (the column still at most 660 pt,
  centred), the header starts right of the traffic lights, with the sidebar toggle first. The toggle's click slides the sidebar (200 ms ease-out, none with Reduce Motion); ⌃⌘S and
  the View menu switch it at once.

## Focus while listening

While `reader.playing`, after 2.0 s with no pointer movement over the window and no key, the reader
header and the control bar fade out (opacity only, 300 ms `ease`). A 2 pt progress line stays along
the bottom of the reader pane (no labels) and the page text runs to the bottom edge.

- They come back on any pointer movement over the window (150 ms, `cubic-bezier(0.23, 1, 0.32, 1)`)
  and on any key (at once: Swift calls `pr_ui_show_chrome` from keyDown before acting on the key). A
  show during a hide turns from the current opacity.
- They never hide while: not playing, the text is loading, the contents panel or the credits are
  open, the scrubber is dragged, "Back to the Word" or a notice shows, the importing overlay shows,
  `chromeHeld` is true, or the pointer stays in the top 52 pt or bottom 96 pt of the reader pane. The
  2 s start again when the hold ends. Reduce Motion keeps the fade (it is opacity only).
- Below 50 % opacity they take no clicks: a click where the bar was goes to the page (a word).
  Space and the media keys are Swift's and keep working.

## State JSON

```json
{
  "items": [
    { "id": "UUID", "title": "Pride and Prejudice", "author": "Jane Austen", "detail": "12% · 5 h 10 min left",
      "cover": "/abs/path/cover.jpg", "progress": 0.12 }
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
    "contents": {
      "open": false,
      "numbers": [ { "value": "58", "label": "of 489 pages" }, { "value": "12", "label": "read today" }, { "value": "40", "label": "pages an hour" } ],
      "chapters": [ { "title": "Chapter 1", "page": "3", "level": 0, "current": false } ],
      "empty": "No chapters in this text."
    }
  },
  "credits": null,
  "sidebarShown": true,
  "chromeHeld": false
}
```

- `author`, `cover`, `selection`, `reader`, `notice`, `credits` may be null. `cover` null: Blood draws a
  plain cover with the title (as `CoverView` does for a text without one). Covers are JPEG or PNG files.
- `look`: "page" | "word" | "cover". `before`, `letter`, `after`: `word` split at its focus letter by
  Swift (`Words.focusIndex`); Blood only measures them.
- `follows`: whether the page keeps the word on the reading line, the one source of truth. A hand
  scroll stops the page following at once and sends PR_EVENT_SCROLLED once; Swift answers `false`.
  When Swift turns it back on ("Back to the Word", another book), the page glides back.
- `reader.loaded` false: the text is still opening; show nothing in the text area.
- `sidebarShown`: whether the sidebar shows (missing: true). Swift flips it on
  `PR_EVENT_TOGGLE_SIDEBAR`, ⌃⌘S and View > Show/Hide Sidebar, and keeps it in UserDefaults.
- `chromeHeld`: a native menu, the open panel or a sheet is up, or the window is not key: the reader's
  header and control bar stay (missing: false).
- `credits`: the credits text (plain, paragraphs separated by blank lines) while the overlay is open.
- The page text, text size and the word being read come through `pr_page_*`, not this JSON.
- Unknown keys are ignored; Swift may add keys without breaking Blood.

## VoiceOver

Blood keeps its own accessibility tree to itself; Swift exposes the main controls as
`NSAccessibilityElement`s. Their frames come from `pr_ui_rect` (where each control was drawn in the
last frame, by its key: `sidebar-toggle`, `paste`, `open`, `row-<id>`, `contents`, `options`, `voice`, `back`, `play`,
`forward`, `show`, `speed`); a control that was not drawn is left out.
