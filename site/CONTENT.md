# Pocket Reader — Website Plan & Copy (v0.3.0)

Target URL: `pocket-reader.tymofyeyev.com`
Format: One-page static macOS app download website (monochrome on pure black, one accent of light, generous space, live interactive Word Reader demo).

---

## 1. Brief

1. **Product**: Pocket Reader is a Mac menu bar app that reads selected text aloud with a local voice when you press Option + Escape (`⌥Esc`), and floats each spoken word in a dark box with one letter fixed in the exact same place.
2. **Audience, in their own words** *(assumption)*: Mac users reading long PDFs, essays, drafts, or docs who say "my eyes are tired from scanning across wide lines," "macOS system voices sound robotic," or "I am not pasting private text into a browser tab just to hear it."
3. **The one behaviour wanted (problem question)**: How do we stop a tired Mac reader in five seconds, get them to press Play (or `⌥Esc`) and feel their eyes stop moving while a local voice reads aloud, and make them click Download?
4. **One promise**: Highlight anything on your Mac, press `⌥Esc`: your Mac reads it aloud locally and lands every spoken word on one fixed letter so your eyes stay still.
5. **The category rule we are breaking**: Reading and TTS sites either sell cloud subscriptions with inflated speed-reading hype ("read 3× faster," "supercharge retention") or read like polite software manuals ("Built to run locally. Questions."). We break both with stark, deadpan physical honesty and a live 600×190 Word Reader panel that proves the headline in one click.
6. **General material (outside sources)** *(assumption)*:
   - Optometrist exam instructions ("Keep your eyes on the dot. Don't move them.").
   - Mechanical typewriter carriage returns (the physical left-right-snap-back chore of reading lines).
   - Studio hardware spec plates and security briefings (exact millisecond/MB figures, zero puffery).
7. **Format constraint**: One static HTML file (`site/public/index.html`, inline CSS and JS, zero external fonts, scripts, or trackers) with seven sections. Monochrome on pure black, one accent of light, Apple-like typography. Zero hype words, zero emoji, zero reading-speed, retention, or focus claims.

---

## 2. Insight, Tension, and Villain

- **Insight**: Reading a screen is a physical eye-chasing chore you only notice when your eyes are cooked; listening alone leaves your eyes with nowhere to park. Put every spoken word on one fixed spot and your eyes finally get to stay still.
- **Tension**: *Every word changes* vs *your eyes stay still* (and beneath it: *a voice that sounds like a person* vs *a machine that never phones home*).
- **Villain**: Scanning across wide walls of screen text, robotic system voices, and cloud paste-boxes that demand an account.

---

## 3. Idea Generation, Shortlist, and Pick

Method: 38 raw ideas were generated across all playbook generators — the six Goldenberg templates **[verified]**, twelve outside frames paired with the insight (Koestler bisociation **[secondary]**), fake-system metaphors, precise timestamps, anaphora ladders, audience questions, and de Bono / Sutherland provocations — then cut to eight on relevance and divergence (Smith et al. **[secondary]**) and scored on the 16-point rubric (0–2 per criterion; pass at 11+/16 with no zero on Relevance or Divergence). An earlier polite draft (`Every word, spoken and held still.` / `One letter stays put.`) was rejected as too bland and re-run for real tension and concrete theatre (Lois **[verified]**, Sullivan **[verified]**, Trott **[verified]**).

### Hero Shortlist (8 ideas scored on the 16-point rubric)

Criteria: **R** Relevance · **D** Divergence · **T/C** Template or collision · **1-S** One-sentence test · **Gap** Curiosity gap · **Tr** Truth · **BL** Brand link · **C&D** Craft & detail.

| # | Hero headline idea | Family | R | D | T/C | 1-S | Gap | Tr | BL | C&D | Total | Verdict |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | **Keep your eyes still. Let your Mac read.** | Frame collision (Optometrist + Mac TTS) | 2 | 2 | 2 | 2 | 2 | 2 | 2 | 2 | **16/16** | **Pass (Pick)** |
| 2 | Stop chasing lines. Let the words come to you. | Voice (Provocation principle) | 2 | 2 | 2 | 2 | 2 | 2 | 1 | 2 | **15/16** | Pass (Runner-up 1) |
| 3 | Don't read this line. Highlight it and press ⌥Esc. | Template (Interactive experiment) | 2 | 2 | 2 | 1 | 2 | 2 | 2 | 2 | **15/16** | Pass (Runner-up 2) |
| 4 | Keep your eyes on the white letter. Your Mac reads the rest. | Frame collision (Optometrist exam) | 2 | 2 | 2 | 2 | 1 | 2 | 2 | 1 | **14/16** | Pass |
| 5 | Now reading: whatever you highlighted. One word at a time. | Frame collision (Media status + word panel) | 2 | 1 | 2 | 2 | 1 | 2 | 2 | 1 | **13/16** | Pass |
| 6 | Input: ⌥Esc. Voice: local. Eyes: still. | Frame collision (Hardware spec plate) | 2 | 2 | 2 | 1 | 2 | 2 | 1 | 1 | **13/16** | Pass |
| 7 | One word. Out loud. Same spot. | Voice (Concrete poetry) | 2 | 2 | 1 | 1 | 2 | 2 | 1 | 2 | **13/16** | Pass |
| 8 | Every word, spoken and held still. *(rejected earlier draft)* | Voice (Paradox) | 2 | 1 | 1 | 1 | 1 | 2 | 1 | 1 | **10/16** | Fail (too polite) |

### Word Reader Section Shortlist (5 finalists from the same raw pool)

| # | Word Reader section headline | Family | R | D | T/C | 1-S | Gap | Tr | BL | C&D | Total | Verdict |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | **No more carriage returns for your eyes.** | Frame collision (Typewriter + screen reading) | 2 | 2 | 2 | 2 | 2 | 2 | 2 | 2 | **16/16** | **Pass (Pick)** |
| 2 | 600 pixels wide. One letter never moves. | Template (Dimensionality alteration) | 2 | 2 | 2 | 2 | 1 | 2 | 2 | 2 | **15/16** | Pass |
| 3 | Every word lands at 40% from the left. | Frame collision (Spec plate / viewfinder) | 2 | 2 | 2 | 2 | 1 | 2 | 2 | 1 | **14/16** | Pass |
| 4 | An optometrist's dot for every paragraph. | Template (Pictorial analogy) | 2 | 2 | 2 | 1 | 2 | 1 | 1 | 2 | **13/16** | Pass |
| 5 | One letter stays put. *(rejected earlier draft)* | Voice (Plain statement) | 2 | 0 | 0 | 2 | 1 | 2 | 1 | 1 | **9/16** | Fail (too bland) |

### Picks and Why

- **Hero pick**: `Keep your eyes still. Let your Mac read.` (**16/16**, Frame collision)
  - **Immediate physical theatre (Lois **[verified]**, Loewenstein **[verified]**: curiosity gap)**: Eight short words collide an optometrist's instruction with Mac text-to-speech. The reader asks "how?" for half a second and sees the live 600×190 Word Reader panel directly below with the prompt `Look at the white letter · ⌥Esc`. Pressing Play proves the line physically.
  - **Zero hype, 100% ownable**: Makes zero speed, focus, or retention claims. Neither a cloud TTS app nor a silent word flasher can say both honestly. The lede immediately supplies concrete mechanics (`⌥Esc`, local voice, every word on one fixed letter) for Ogilvy's proof check **[verified]**.
- **Word Reader section pick**: `No more carriage returns for your eyes.` (**16/16**, Frame collision)
  - **Instant mental picture (Gomringer **[verified]**, Koestler **[secondary]**)**: Collides the mechanical snap-back of a typewriter with the eye movement of reading lines on a screen, paired directly with a live HTML specimen stacking four words onto a single `40%` vertical hairline (`i[t]`, `t[e]xt`, `re[a]ding`, `hig[h]lighted`).

---

## 4. Final Page Copy (Section by Section)

### Top Bar
- **Brand**: `Pocket Reader` (with 28×28 app icon)
- **Links**: `Word Reader` (`#word-reader`) · `How it works` (`#how`) · `Download` (`#download`) · `Source on GitHub` (`https://github.com/sargon17/pocket-reader`)

### Section 1: Hero & Interactive Word Reader Demo
- **Headline**: `Keep your eyes still. Let your Mac read.`
- **Support line**: `Highlight anything on your Mac and press ⌥Esc. Pocket Reader speaks it aloud locally and lands every word on one fixed letter, in step with the voice.`
- **Primary button**: `Download for Mac` (`https://github.com/sargon17/pocket-reader/releases/download/v0.3.0/PocketReader-0.3.0.dmg`)
- **Secondary link**: `Source on GitHub` (`https://github.com/sargon17/pocket-reader`)
- **Sub-label**: `Free · v0.3.0 · macOS 14 or later · Apple Silicon · ~180 MB`
- **Live Word Reader panel**: 600×190 proportions, `#1c1c1c` solid surface, monospaced word with focus letter fixed at 40% in `#ffffff` and surrounding letters dimmed to `60%`; initial still word derived from `DEMO_WORDS[0]` (`Select`); three real buttons (`Back one sentence`, `Play`/`Pause`, `Stop (⌥Esc)`); companion bar with progress, state (`Ready · Michael` / `Reading · Michael` / `Paused · Michael`), prompt (`Look at the white letter · ⌥Esc` / `Press ⌥Esc to stop`), and `1.00×` to `2.00×` speed control; selectable transcript derived from `DEMO_WORDS`.
- **Demo footnote**: `A real recording from Pocket Reader's own local voice engine (Michael). Highlight the passage above and press ⌥Esc, or click the panel.`

### Section 2: Word Reader (`#word-reader`)
- **Headline**: `No more carriage returns for your eyes.`
- **Support line**: `Turn on Word Reader from the menu bar panel's ⋯ menu. One solid panel floats above any app and lands every spoken word on the exact same spot.`
- **Visual**: Live HTML alignment specimen (four words stacked on a `40%` vertical hairline: `it`, `text`, `reading`, `highlighted`; caption: `600 × 190 pt. Focus letter nailed at 40% from the left.`).
- **Four concrete facts**:
  - **Never steals your keyboard.** `Floats above any app and never takes keyboard focus from what you are working on. Drag it anywhere; it remembers where you put it.`
  - **Typically within 25 ms of the voice.** `Measured on an M3 Pro with a 114-word passage: median 11 ms at 1×, 0 ms at 1.5×, 23 ms early at 2×. After a pause, the next word can show early.`
  - **Solid, not glass.** `No blur behind the letters. The panel stays opaque so every word reads cleanly over code, slides, or white pages. Three buttons at the bottom: back one sentence, pause, stop.`
  - **Off until you ask for it.** `Turn Word Reader on in the ⋯ menu. The first time, the app downloads a 205 MB word-timing model that runs locally on your Mac. Remove it anytime from the same menu.`

### Section 3: How it works (`#how`)
- **Headline**: `Three steps. Zero paste-boxes.`
- **Support line**: `No browser tab, no account, no copy-and-paste. Pocket Reader waits in your menu bar.`
- **Steps**:
  1. **Highlight anything.** `An article, a PDF, a draft, a long message. Any app on your Mac.`
  2. **Press ⌥Esc.** `The voice starts in 0.1 to 0.2 seconds. Press ⌥Esc again and it stops on the spot.`
  3. **Listen, or watch the words land.** `Set speed from 1.0× to 2.0× with natural pitch, switch voices, or flip on Word Reader in the ⋯ menu.`

### Section 4: Local & Private (`#local`)
- **Headline**: `Nothing leaves this Mac. Not even a comma.`
- **Support line**: `No account, no cloud, no subscription. A small C++ and ONNX engine inside the app does the work.`
- **2×2 grid**:
  - **Reading needs no internet.** `Your text and audio stay on your Mac. The only network use is downloading extra voices or the optional 205 MB word-timing model if you choose them.`
  - **0.1 to 0.2 seconds to first sound.** `Runs Kyutai's Pocket TTS directly on Apple Silicon. On an M3 Pro, it generates speech about 9 to 12× faster than real time.`
  - **Michael built in. 18 more on demand.** `Nineteen English voices in total. Michael is ready the moment you open the app; the other eighteen download inside the app at 2 to 4 MB each.`
  - **1.0× to 2.0×, natural pitch.** `Listen anywhere from 1.0× to 2.0× speed while the pitch stays natural. Word Reader tracks the audio clock directly, so the words stay in step at every speed.`

### Section 5: Download (`#download`)
- **Headline**: `Free. Signed by Apple. ~180 MB.`
- **Support line**: `For Apple Silicon Macs running macOS 14 or later. Notarized by Apple, so it opens without Gatekeeper warnings.`
- **Specs**:
  - Version: `0.3.0`
  - Download size: `About 180 MB (.dmg)`
  - Word Reader model: `Optional 205 MB download inside the app (removable)`
  - Requirements: `macOS 14 or later, Apple Silicon (M1 or newer)`
  - Permission: `Accessibility (asked on first launch to read selected text)`
- **Primary button**: `Download PocketReader-0.3.0.dmg`
- **Secondary link**: `View source on GitHub`

### Section 6: FAQ (`#faq`)
- **Headline**: `Before you grant Accessibility.`
- **Support line**: `Fair questions to ask a Mac app before letting it read your selection.`
- **Items**:
  1. `Why does it ask for Accessibility permission?`
  2. `How do I turn on Word Reader?`
  3. `Does it send my text or audio anywhere?`
  4. `How do the extra voices work?`
  5. `Will it run on my Mac?`
  6. `Is it really free? Where is the code?`

### Section 7: Footer
- `Made by Mykhaylo Tymofyeyev · Source on GitHub · Download v0.3.0`
- `Built with Kyutai's Pocket TTS (CC BY 4.0 weights), PocketTTS.cpp, ONNX Runtime, and Meta's MMS forced aligner (CC BY-NC 4.0, non-commercial) run by audio.cpp (Apache-2.0). Voice recordings come from VCTK and other free-licence datasets (CC BY 4.0, CC0).`

---

## 5. Meta Tags

- **Meta title** *(56 chars, ≤ 60)*:
  `Pocket Reader — Keep your eyes still. Let your Mac read.`
- **Meta description** *(140 chars, ≤ 155)*:
  `Highlight text in any Mac app and press Option+Escape. Pocket Reader reads it aloud locally and lands every spoken word on one fixed letter.`
- **og:title** *(56 chars)*:
  `Pocket Reader | Keep your eyes still. Let your Mac read.`

---

## 6. Fact-Check, Rights, and Test Plan

| Page section | Claim on the page | Verified source fact |
|---|---|---|
| Top Bar / Hero / Download / FAQ / Footer | "Source on GitHub" / "source code is public on GitHub" (`https://github.com/sargon17/pocket-reader`), no "open source" claim | Public on GitHub; no licence chosen yet. |
| Hero / How it works | Highlight text in any app, press `⌥Esc` (Option + Escape), speaks aloud; press `⌥Esc` again to stop | Verified app behaviour. |
| Hero / How it works / Local | First audio arrives in 0.1 to 0.2 seconds; M3 Pro generates ~9 to 12× faster than real time | Verified brief fact list. |
| Hero / Download / FAQ | Free; v0.3.0; macOS 14 or later; Apple Silicon (M1 or newer); about 180 MB | Verified v0.3.0 release specs (`PocketReader-0.3.0.dmg`, size ~180 MB pending confirmation). |
| Hero / Word Reader / FAQ | Word Reader: floating solid 600×190 panel, one word at a time, focus letter held at 40% from the left, other letters dimmed, back one sentence / pause / stop, floats over any app without taking keyboard focus, remembers position, off until enabled in `⋯` menu | Verified from `WordPanel.swift`, `WordTimeline.swift`, and brief. |
| Word Reader / Download / FAQ | Optional 205 MB word-timing model fetched on first enable, runs locally, audio and text stay on Mac, removable from same menu | Verified v0.3.0 brief. |
| Word Reader | Measured on one M3 Pro with one 114-word passage: word typically appears within about 25 ms of the voice (median 11 ms at 1×, 0 ms at 1.5×, 23 ms early at 2×); after a pause next word can show early | Verified v0.3.0 measurement, stated with "typically" and pause caveat. |
| Local / FAQ | Reading needs no internet; optional voices (18 × 2–4 MB, Michael built in, 19 total) and optional 205 MB word-timing model are the only network use | Verified v0.3.0 brief. |
| Local / How it works | Playback speed 1.0× to 2.0× with natural pitch; Word Reader follows audio clock at every speed | Verified app behaviour. |
| Download / FAQ | Signed and notarized by Apple; only Accessibility permission asked on first launch | Verified app behaviour. |
| Footer | Made by Mykhaylo Tymofyeyev (`https://tymofyeyev.com`); Kyutai's Pocket TTS (CC BY 4.0 weights), PocketTTS.cpp, ONNX Runtime, Meta's MMS forced aligner (CC BY-NC 4.0, non-commercial) run by audio.cpp (Apache-2.0); VCTK and free-licence datasets (CC BY 4.0, CC0) | Verified credits list. |

- **Rights check**: Every headline, subhead, body sentence, FAQ answer, and demo script line (`site/demo.txt`) is newly written original text. No third-party poems, quotes, or slogans are used. No competing products are named or imitated. No reading-speed, retention, or focus claims are made.
- **Pre-test**: Show the hero above the fold to 5 people for 5 seconds with no explanation; ask what the app does and whether they want to click Play.
- **Verification checks**: Headless Chromium verification at 1440, 768, 390, and 360 px widths with zero horizontal overflow; focus-letter horizontal center invariance across short and 21-character words; live test of Play, Pause, Back one sentence, Stop, 1.0×–2.0× speed, and `⌥Esc`.
