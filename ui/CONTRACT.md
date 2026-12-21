# The window contract (Swift ↔ Rune)

Rune draws the whole content of the library window. Swift owns the window, the state and the logic.
The C interface is `c/include/pocket_reader_ui.h`; this file describes the JSON of `pr_ui_set_state`.

## Who does what

| Rune (ui/src) | Swift (Sources/PocketReader) |
|---|---|
| Sidebar: toolbar (Paste, Open File…), rows with cover, title, author, detail; selection; "No texts" | The `NSWindow`, its title (for ⌘-Tab, Mission Control, VoiceOver), the traffic lights |
| Empty state ("Nothing to read yet" / "Pick a text", Paste Text, Open File…) | `NSOpenPanel`, the drop destination, the refusal and delete `NSAlert` sheets |
| Reader header: title, subtitle, Contents and Options buttons | Native `NSMenu`s for PR_MENU_* (speed, show, options, row, chapter) at the given point |
| Page (as in the spike), One Word, Cover views | Every keyboard shortcut (Space, ←, →, ⌘[, ⌘], M, ⌘+, ⌘−, ⌘1–3, ⌘T, ⌘V, ⌘O, Delete, Esc) |
| Notice capsule and "Back to the Word" capsule | `Books`, `Reader`, `Library`, `BookSpeaker`, media keys, Now Playing |
| Control bar: scrubber, page label, voice, back, play, forward, show, speed, time left | Formatting every label (strings arrive ready to show) |
| Contents panel (overlay, anchored under the Contents button) and the Credits overlay | Sending state and the word; acting on events |
| Importing overlay and the drop highlight | |

Rune keeps only view state that Swift never needs: hover, pressed, scroll offsets, the scrub thumb
while dragging, animations. Every label is a ready string from Swift; Rune does no formatting.

## Layout rules (fix the #17 problems)

- The window's minimum content size is 720 × 480. The sidebar is 260 pt wide (220 below 860 pt window
  width). At every width the control bar never overlaps: from narrow to wide, drop in this order the
  page label, then the time left; the transport (voice, back, play, forward, show) and the speed
  always show. Check at 720, 900 and 1400 pt wide.
- The text column is at most 660 pt wide, centred. Readable in light, dark and high contrast.

## State JSON

```json
{
  "items": [
    { "id": "UUID", "title": "Pride and Prejudice", "author": "Jane Austen", "detail": "12% · 5 h 10 min left",
      "cover": "/abs/path/cover.jpg" }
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
  "credits": null
}
```

- `author`, `cover`, `selection`, `reader`, `notice`, `credits` may be null. `cover` null: Rune draws a
  plain cover with the title (as `CoverView` does for a text without one). Covers are JPEG or PNG files.
- `look`: "page" | "word" | "cover". `before`, `letter`, `after`: `word` split at its focus letter by
  Swift (`Words.focusIndex`); Rune only measures them.
- `follows`: whether the page keeps the word on the reading line, the one source of truth. A hand
  scroll stops the page following at once and sends PR_EVENT_SCROLLED once; Swift answers `false`.
  When Swift turns it back on ("Back to the Word", another book), the page glides back.
- `reader.loaded` false: the text is still opening; show nothing in the text area.
- `credits`: the credits text (plain, paragraphs separated by blank lines) while the overlay is open.
- The page text, text size and the word being read come through `pr_page_*`, not this JSON.
- Unknown keys are ignored; Swift may add keys without breaking Rune.

## VoiceOver

Rune keeps its own accessibility tree to itself; Swift exposes the main controls as
`NSAccessibilityElement`s. Their frames come from `pr_ui_rect` (where each control was drawn in the
last frame, by its key: `paste`, `open`, `row-<id>`, `contents`, `options`, `voice`, `back`, `play`,
`forward`, `show`, `speed`); a control that was not drawn is left out.
