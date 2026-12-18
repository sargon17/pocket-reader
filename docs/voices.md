# Voices and their licences

Pocket Reader ships **michael** inside the app. The other allowed voices are downloaded on demand from
`https://github.com/sargon17/pocket-reader/releases/download/voices-english_2026-10/`.
`Resources/voices.json` is the catalogue. Only CC0 and CC BY voices are in it.

A voice file (`<id>.kv`) is the FlowLM state of the model after it has read a short recording of a speaker.
It is not audio, but it is derived from the recording, so the licence of the recording applies.

Checked on 2026-12-19. Voice id → source recording: `pocket_tts/utils/utils.py`
(`_ORIGINS_OF_PREDEFINED_VOICES`, pocket-tts 4.0.1). Dataset licences: the
[kyutai/tts-voices README](https://huggingface.co/kyutai/tts-voices/blob/main/README.md), checked against each
upstream page where one exists.

## Decisions

| id | Source recording (`kyutai/tts-voices/…`) | Dataset | Licence | Decision | Attribution needed |
|---|---|---|---|---|---|
| michael | `vctk/p360_023_enhanced.wav` | VCTK | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | **allowed, bundled** | VCTK citation |
| anna | `vctk/p228_023_enhanced.wav` | VCTK | CC BY 4.0 | allowed | VCTK citation |
| vera | `vctk/p229_023_enhanced.wav` | VCTK | CC BY 4.0 | allowed | VCTK citation |
| fantine | `vctk/p244_023_enhanced.wav` | VCTK | CC BY 4.0 | allowed | VCTK citation |
| charles | `vctk/p254_023_enhanced.wav` | VCTK | CC BY 4.0 | allowed | VCTK citation |
| paul | `vctk/p259_023_enhanced.wav` | VCTK | CC BY 4.0 | allowed | VCTK citation |
| eponine | `vctk/p262_023_enhanced.wav` | VCTK | CC BY 4.0 | allowed | VCTK citation |
| azelma | `vctk/p303_023_enhanced.wav` | VCTK | CC BY 4.0 | allowed | VCTK citation |
| george | `vctk/p315_023_enhanced.wav` | VCTK | CC BY 4.0 | allowed | VCTK citation |
| mary | `vctk/p333_023_enhanced.wav` | VCTK | CC BY 4.0 | allowed | VCTK citation |
| jane | `vctk/p339_023_enhanced.wav` | VCTK | CC BY 4.0 | allowed | VCTK citation |
| eve | `vctk/p361_023_enhanced.wav` | VCTK | CC BY 4.0 | allowed | VCTK citation |
| alba | `alba-mackenna/casual.wav` | Alba MacKenna character voices (Kyutai) | CC BY 4.0 | allowed (see note 1) | "Alba MacKenna" |
| marius | `voice-donations/Selfie.wav` | Unmute Voice Donation Project | [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) | allowed | none (thanks given) |
| javert | `voice-donations/Butter.wav` | Unmute Voice Donation Project | CC0 1.0 | allowed | none (thanks given) |
| bill_boerst | `voice-zero/bill_boerst.wav` | Voice-Zero, from LibriVox reader [Bill Boerst](https://librivox.org/reader/4788) | CC0 1.0 | allowed (see note 2) | none (credit given) |
| peter_yearsley | `voice-zero/peter_yearsley.wav` | Voice-Zero, from LibriVox reader [Peter Yearsley](https://librivox.org/reader/167) | CC0 1.0 | allowed (see note 2) | none (credit given) |
| stuart_bell | `voice-zero/stuart_bell.wav` | Voice-Zero, from LibriVox reader [Stuart Bell](https://librivox.org/reader/1870) | CC0 1.0 | allowed (see note 2) | none (credit given) |
| caro_davy | `voice-zero/caro_davy.wav` | Voice-Zero, from LibriVox reader [Caro Davy](https://librivox.org/reader/10955) | CC0 1.0 | allowed (see note 2) | none (credit given) |
| cosette | `expresso/ex04-ex02_confused_001_channel1_499s.wav` | [Expresso](https://speechbot.github.io/expresso/) | CC BY-NC 4.0 (NonCommercial) | **excluded** | – |
| jean | `ears/p010/freeform_speech_01_enhanced.wav` | [EARS](https://sp-uhh.github.io/ears_dataset/) | CC BY-NC 4.0 (NonCommercial) | **excluded** | – |

Result: 19 allowed (1 bundled, 18 downloadable), 2 excluded.

Licence evidence:

- **VCTK**: the [Edinburgh DataShare record](https://datashare.ed.ac.uk/handle/10283/3443) says "Creative Commons
  Attribution 4.0 International Public License". The Kyutai README says the same.
- **Expresso**: the [project page](https://speechbot.github.io/expresso/) says CC BY-NC 4.0, and so does the Kyutai
  README ("Non-commercial use only").
- **EARS**: the [project page](https://sp-uhh.github.io/ears_dataset/) and the
  [paper](https://arxiv.org/abs/2406.06185) say CC BY-NC 4.0. The Kyutai README says the same.
- **Voice donations**: the Kyutai README says "licensed as CC0". This is Kyutai's own project, so Kyutai is the
  licensor.
- **Voice-Zero**: the [repository licence](https://github.com/OwenTyme/voice-zero/blob/main/LICENSE.md) puts the
  `voices/` folder under CC0, and its README lists each speaker with the LibriVox source. LibriVox recordings are
  [dedicated to the public domain](https://librivox.org/pages/public-domain/). The Kyutai README says CC0 too.
- **Alba MacKenna**: only the Kyutai README says "Released under the CC BY 4.0 licence". See note 1.

Notes:

1. **alba** rests on Kyutai's statement alone. I found no upstream page for the recordings. Kyutai distributes
   and licenses them, so this is a clear statement from the rightsholder's side, but it is the one voice with no
   second source. Remove it from `voices.json` if you want two sources for every voice.
2. **Voice-Zero voices** are noise-reduced and resynthesised copies of the LibriVox recordings, prepared by
   the Voice-Zero maintainer. CC0 is the maintainer's dedication; the underlying LibriVox recordings are in the
   public domain by the readers' dedication.
3. All voices passed through Kyutai's processing (loudness, `_enhanced` clean-up by ai-coustics for VCTK) and then
   our export (voice state → `.kv`, fp16). CC BY requires us to say that we changed the material; the notices file does.

## Required attribution

For CC BY voices the attribution is in `THIRD_PARTY_NOTICES.md`: creator, source link, licence link, and a note
of the changes. The app must include that file. CC0 voices need nothing; the notices file credits them anyway.

## Files

`build/voices-upload/<id>.kv` (not committed) are the release assets for the 18 downloadable voices, plus
`SHA256SUMS`. Their SHA-256 and size are in `Resources/voices.json`. They come from
`spike/cpp-engine/2026-10/export_onnx.py --voice …`, which converts
`languages/english/embeddings/<id>.safetensors` of `kyutai/pocket-tts-without-voice-cloning`
(revision `0fc18535ef60b43603130f82832a2b6dbbe6b04b` when I ran it) into the runtime's `.kv` format.

The michael file from this export has the same SHA-256 as the spike's michael.kv
(`9a14d0a8ad3eb6522af57fb41d1175624fd9cf0adddcebf8b92d6b72f37a9214`).

Total download for all 18 voices: 56,072,040 bytes (56.1 MB). Each voice is 1.8 to 3.8 MB.

## Listening check (Whisper)

Each voice spoke "The quick brown fox jumps over the lazy dog, then walks quietly home through the old garden
before sunset." (19 words) with the C++ CLI, `--precision mixed`, temperature 0.3. `small.en` transcribed the WAV.

17 voices (and michael) came back word for word. **marius** read "through" as "to" once. I rendered it three
more times: "then" became "and" once, "to" once, and one was perfect. No words were dropped, but marius is the
least clear voice. It stays in the catalogue.

| id | Words matched | Transcript differences |
|---|---|---|
| michael, javert, alba, anna, vera, fantine, charles, paul, eponine, azelma, george, mary, jane, eve, bill_boerst, peter_yearsley, stuart_bell, caro_davy | 19/19 | none |
| marius | 18/19 | "through" heard as "to" (3 more renders: "then"→"and"; "through"→"to"; none) |

This is a check that the files load and the speech is intelligible. It does not judge how the voices sound.
