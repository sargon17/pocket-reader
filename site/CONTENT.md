# Pocket Reader — Website Plan & Copy (v0.3.0)

Target URL: `pocket-reader.tymofyeyev.com`
Format: One-page static macOS app download website (monochrome on pure black, one accent of light, generous space, live interactive Word Reader demo).

---

## 1. Brief

1. **Product**: Pocket Reader is a Mac menu bar app that reads selected text aloud with a local voice when you press Option + Escape (`⌥Esc`), and floats each spoken word in a dark box with one letter fixed in the exact same place.
2. **Audience, in their own words** *(assumption)*: Mac users reading long PDFs, essays, drafts, or docs who say "my eyes are tired from scanning across wide lines," "macOS system voices sound robotic," or "I am not pasting private text into a browser tab just to hear it."
3. **The one behaviour wanted (problem question)**: How do we stop a tired Mac reader in five seconds, get them to press Play (or `⌥Esc`) and feel their eyes stop moving while a local voice reads aloud, and make them click Download?
4. **One promise**: Highlight anything on your Mac, press `⌥Esc`: your Mac reads it aloud locally and shows each word as it is spoken, with one letter always in the same spot.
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
  - **Zero hype, 100% ownable**: Makes zero speed, focus, or retention claims. Neither a cloud TTS app nor a silent word flasher can say both honestly. The lede immediately supplies concrete mechanics (`⌥Esc`, local voice, each word in the same spot) for Ogilvy's proof check **[verified]**.
- **Word Reader section pick**: `No more carriage returns for your eyes.` (**16/16**, Frame collision)
  - **Instant mental picture (Gomringer **[verified]**, Koestler **[secondary]**)**: Collides the mechanical snap-back of a typewriter with the eye movement of reading lines on a screen, paired directly with a live HTML specimen stacking four words onto a single `40%` vertical hairline (`i[t]`, `t[e]xt`, `re[a]ding`, `hig[h]lighted`).

---

## Current message

- **Who**: engineers. They now read all day: agent output (Claude Code and others), papers, docs, pull requests, posts.
- **Problem**: AI writes faster than they can read.
- **Answer**: highlight it, hear it at up to 2×, see each word as it is spoken, and get to the end.
- **Headline**: `AI writes faster than you read. Catch up.` This replaces the hero and Word Reader picks in section 3.

What we may claim:

- **Faster, with the number.** 114 words in 20.2 s at 2× is about 340 words a minute (Michael, one passage, M3 Pro). Adults read
  non-fiction silently at 238 words a minute on average (Brysbaert 2019, doi 10.1016/j.jml.2019.104047, 190 studies).
- **Attention**: say what happens (the voice keeps moving, one word at a time, go back a sentence). Promise no measured effect.
- **Not "understand better".** A meta-analysis of 30 studies found only a small benefit of reading while listening (g = .18, and none
  when readers set their own pace; Clinton-Lisell 2023). Reading without being able to go back lowers comprehension (Schotter, Tran
  and Rayner 2014).

## 4. Final Page Copy (Section by Section)

### Top Bar
- **Brand**: `Pocket Reader` (with 28×28 app icon)
- **Links**: `Word Reader` (`#word-reader`) · `How it works` (`#how`) · `Download` (`#download`) · `Source on GitHub` (`https://github.com/sargon17/pocket-reader`)

Plain words first: say what it does for the reader. Leave out how it is built (engines, models, chips, milliseconds,
notarization, file names, version numbers). Licences require the credits, so they stay in the footer.

### Hero: AI writes faster than you read. Catch up.
  Claude Code plans, papers, docs, posts. Highlight the text and press ⌥Esc. Hear it at up to 2×, see each word as it is spoken, and get to the end.
  Free · For Macs with an Apple chip, macOS 14 or later
  Pocket Reader is for Mac. Open this page on your Mac to download it.
  This is Michael, one of the app's voices. Press play, or ⌥Esc.

### Get through today's pile.
  At 2×, Pocket Reader covers about 340 words a minute. Most people read about 240.
  - Claude Code's plan 1,500 words 4 min
  - The design doc 2,700 words 8 min
  - That post everyone shared 1,000 words 3 min
  - The paper behind it 8,000 words 24 min
  An example day, at 2×.
  Word Reader. The white letter never moves.
- **Mind drifting?**
  The voice keeps moving and takes you with it.
- **Missed something?**
  One button takes you back a sentence.
- **Losing your place?**
  One word at a time. There is no line to lose.
- **Eyes tired?**
  Close them. The voice keeps reading.

### No copying. No pasting.
  Pocket Reader waits in your menu bar and works right where the text is.
- **Highlight anything.**
  An agent's answer, a paper, a pull request, a long thread. Any app on your Mac.
- **Press ⌥Esc.**
  The voice starts right away. Press ⌥Esc again to stop.
- **Listen, or follow along.**
  Just listen, or turn on Word Reader in the ⋯ menu to see each word.

### Some reading is nobody else's business.
  Internal docs, unreleased plans, private messages. The voice lives on your Mac, so the text never leaves it.
- **Works offline.**
  On a plane, on a train, with the Wi-Fi off. You only need the internet to download the app and its extras.
- **No account.**
  Nothing to sign up for and nothing to pay. Open it and start listening.
- **19 voices.**
  Michael is ready when you open the app. Pick from eighteen more English voices in the menu.
- **Stays out of your way.**
  Word Reader floats over any app, and you can keep typing underneath. Drag it wherever you like.

### Forty tabs open. Start with one.
  Pocket Reader is free. You need a Mac with an Apple chip (M1 or newer) and macOS 14 or later; the download is about 180 MB.
  Pocket Reader is for Mac. Open this page on your Mac to download it.

### Questions
- **Why does it ask for permission on first launch?**
  To read the text you highlight in other apps, it needs what macOS calls Accessibility access. It is the only permission it asks for.
- **How do I turn on Word Reader?**
  Click Pocket Reader in the menu bar, open the ⋯ menu and choose Word Reader. The first time, it downloads 205 MB, which you can remove from the same menu.
- **Is it really faster than reading?**
  At 2×, for most people, yes: about 340 words a minute in our test. Adults read non-fiction at 238 words a minute on average. If you already read faster than that, use it when your eyes are tired or your mind keeps drifting.
- **Does it send my text anywhere?**
  No. Everything happens on your Mac, and it works without the internet. It only goes online to download extra voices or Word Reader, when you ask for them.
- **Will it run on my Mac?**
  Yes, if it has an Apple chip (M1 or newer) and macOS 14 or later. To check, open the Apple menu and choose About This Mac.
- **Is it really free? Where is the code?**
  Yes, it is free. The source code is public on GitHub.

### Footer
  Made by Mykhaylo Tymofyeyev · Source on GitHub · Download
  Built with Kyutai's Pocket TTS (CC BY 4.0 weights), PocketTTS.cpp, ONNX Runtime, and Meta's MMS forced aligner (CC BY-NC 4.0, non-commercial) run by audio.cpp (Apache-2.0). Voice recordings come from VCTK and other free-licence datasets (CC BY 4.0, CC0).

---

## 5. Meta Tags

- **Meta title**: `Pocket Reader: AI writes faster than you read. Catch up.`
- **Meta description**: `For everything engineers have to read now. Highlight it, press Option+Escape, and hear it at up to 2× while you see each word. Free, for Mac.`
- **og:title**: `Pocket Reader | AI writes faster than you read. Catch up.`
- **og:description**: `Agent output, papers, posts: hear it at up to 2× and see each word as it is spoken. Free for Mac.`

---

## 6. Fact-Check, Rights, and Test Plan

| Page section | Claim on the page | Verified source fact |
|---|---|---|
| Top Bar / Hero / Download / FAQ / Footer | "Source on GitHub" / "source code is public on GitHub" (`https://github.com/sargon17/pocket-reader`), no "open source" claim | Public on GitHub; no licence chosen yet. |
| Hero / How it works | Highlight text in any app, press `⌥Esc` (Option + Escape), speaks aloud; press `⌥Esc` again to stop | Verified app behaviour. |
| Hero / How it works / Local | The voice starts right away (first audio in 0.1 to 0.2 seconds) | Verified brief fact list. |
| Hero / Download / FAQ | Free; v0.3.0; macOS 14 or later; Apple Silicon (M1 or newer); about 180 MB | Verified v0.3.0 release specs (`PocketReader-0.3.0.dmg`, 180,314,186 bytes). |
| Hero / Word Reader / FAQ | Word Reader: floating solid 600×190 panel, one word at a time, focus letter held at 40% from the left, other letters dimmed, back one sentence / pause / stop, floats over any app without taking keyboard focus, off until enabled in `⋯` menu | Verified from `WordPanel.swift`, `WordTimeline.swift`, and brief. |
| Word Reader / Download / FAQ | Optional 205 MB word-timing model fetched on first enable, runs locally, audio and text stay on Mac, removable from same menu | Verified v0.3.0 brief. |
| Local / FAQ | Reading needs no internet; optional voices (18 × 2–4 MB, Michael built in, 19 total) and optional 205 MB word-timing model are the only network use | Verified v0.3.0 brief. |
| Local / How it works | Playback speed 1.0× to 2.0× with natural pitch; Word Reader follows audio clock at every speed | Verified app behaviour. |
| Download / FAQ | Only Accessibility permission asked on first launch | Verified app behaviour. |
| Footer | Made by Mykhaylo Tymofyeyev (`https://tymofyeyev.com`); Kyutai's Pocket TTS (CC BY 4.0 weights), PocketTTS.cpp, ONNX Runtime, Meta's MMS forced aligner (CC BY-NC 4.0, non-commercial) run by audio.cpp (Apache-2.0); VCTK and free-licence datasets (CC BY 4.0, CC0) | Verified credits list. |

- **Rights check**: Every headline, subhead, body sentence, FAQ answer, and demo script line (`site/demo.txt`) is newly written original text. No third-party poems, quotes, or slogans are used. No competing products are named or imitated. Reading speed is claimed only with the numbers under "Current message". No retention, comprehension or measured focus claims are made.
- **Pre-test**: Show the hero above the fold to 5 people for 5 seconds with no explanation; ask what the app does and whether they want to click Play.
- **Verification checks**: Headless Chromium verification at 1440, 768, 390, and 360 px widths with zero horizontal overflow; focus-letter horizontal center invariance across short and 21-character words; live test of Play, Pause, Back one sentence, Stop, 1.0×–2.0× speed, and `⌥Esc`.
