# Third-party notices

Pocket Reader (the app and this repository) is MIT-licensed. It contains or downloads the third-party material below.
Each item lists its author, its licence and what we changed.

Contents:

1. [Software in the app](#1-software-in-the-app)
2. [Speech model weights](#2-speech-model-weights)
3. [Voices](#3-voices)
4. [Licence texts](#4-licence-texts)

## 1. Software in the app

| Component | Used for | Licence | Source |
|---|---|---|---|
| PocketTTS.cpp (VolgaGerm, commit e801e7d) with our patches | the speech engine (`libpocket_tts.dylib`) | MIT | https://github.com/VolgaGerm/PocketTTS.cpp |
| ONNX Runtime 1.23.2 (Microsoft) | runs the model files (`libonnxruntime.1.23.2.dylib`) | MIT | https://github.com/microsoft/onnxruntime |
| SentencePiece 0.2.1 (Google) | turns text into tokens | Apache-2.0 | https://github.com/google/sentencepiece |
| polyg2p 0.1.0 (Maxim Melichov and contributors) with our changes | turns English text into sounds for the Blue voices (`libpocket_blue.dylib`) | Apache-2.0 | https://pypi.org/project/polyg2p/ |
| audio.cpp (commit ae2820b, ShugoAI LLC, with changes by pingdotgg) | finds when each word is spoken, for Word Reader (`libaudiocpp.dylib`) | Apache-2.0 | https://github.com/pingdotgg/audio.cpp |
| Blood 0.0.22: its runtime, standard library and `ui` package (Anomaly) | draws the library window (`libpocket_reader_ui.dylib`) | MIT | https://github.com/anomalyco/blood |
| dr_libs: dr_wav, dr_mp3, dr_flac (David Reid) | audio file support inside the engine | public domain (Unlicense) or MIT-0, your choice | https://github.com/mackron/dr_libs |
| ZIPFoundation 0.9.21 (Thomas Zoechling) | opens EPUB files, in the library | MIT | https://github.com/weichsel/ZIPFoundation |
| Readability (Mozilla; Arc90 Inc) | finds the article in a web page (`ArticleReadability.js`), unmodified; its licence is beside it in the app's `Resources/Article` | Apache-2.0 | https://github.com/mozilla/readability |
| pocket-tts 4.0.1 (Kyutai) | the model exporter (`tools/export_onnx.py`) is derived from it; it is a build tool and is not in the app | MIT | https://github.com/kyutai-labs/pocket-tts |

Besides Apple system frameworks (AppKit, SwiftUI, AVFoundation, PDFKit, MediaPlayer, Carbon, CryptoKit,
NaturalLanguage, ServiceManagement and others), the Swift app uses one Swift package: ZIPFoundation, through
`ReaderCore` (the text, EPUB, PDF and Markdown code it shares with the iPhone app). Its licence is MIT,
"Copyright (c) 2017-2026 Thomas Zoechling"; the MIT text is in section 4.

Notes:

- The PocketTTS.cpp licence is "MIT License, Copyright (c) 2026 VolgaGerm". Our changes to its `pocket_tts.cpp` are
  listed in `third_party/PocketTTS.cpp/PATCHES.md`.
- ONNX Runtime is the unmodified Microsoft release. Its own bundled list of third-party notices
  (`ThirdPartyNotices.txt`, in the ONNX Runtime release archive) applies to it.
- audio.cpp is unmodified and built with only its MMS forced aligner, without eSpeak-ng. Its licence, and those of
  the libraries inside it (ggml, SentencePiece, utf8proc, LZ4, cJSON, libyaml), are in `audio.cpp-LICENSE.txt` and
  `audio.cpp-ThirdPartyNotices.txt`.
- SentencePiece is used as a static library inside `libpocket_tts.dylib`, unmodified except for a build-time
  compatibility patch of one header.
- polyg2p is built from its source with the other languages left out and a C interface added (`scripts/build-blue.sh`).
  Its licence, its notices and those of the Rust libraries inside it are in `Licenses/Blue` in the app and in
  `third_party/Blue/Licenses` here.
- Blood is unmodified. Its licence is "MIT License, Copyright (c) 2026 Anomaly"; the MIT text is in section 4.
- pocket-tts is licensed MIT by Kyutai. The MIT text is in section 4.

## 2. Speech model weights

**Pocket TTS** by [Kyutai](https://kyutai.org/), https://huggingface.co/kyutai/pocket-tts-without-voice-cloning
(language `english`, release 2026-10), licensed under
[Creative Commons Attribution 4.0 International (CC BY 4.0)](https://creativecommons.org/licenses/by/4.0/).

**Changes we made:** we converted the weights to ONNX with `tools/export_onnx.py`, replaced the transformer GELU with
its tanh approximation, quantized the flow head and the Mimi decoder to INT8, and stored the weights of the main
language model in 8 bits, in blocks of 32 (`tools/shrink_model.py`). Kyutai did not make or endorse these changes, and does not endorse Pocket Reader.

The model card also asks that the model is not used for voice impersonation without consent, for
disinformation or deception, or for illegal, harmful or abusive content. Pocket Reader only reads text the user
selects, aloud, in one of the voices listed below.

**Blue** (optional), the model BlueTTS (BlueV3) by Maxim Melichov, https://huggingface.co/notmax123/BlueV3-onnx, MIT except
for the parts below. Its speech is made by a machine: say so when you share it. It is not in the app or this repository.
The app downloads it after the user agrees to its use rules.

- Its audio decoder is fine-tuned from the [Supertonic-3](https://huggingface.co/Supertone/supertonic-3) vocoder by Supertone
  and is under the BigScience OpenRAIL-M licence, with **use restrictions that apply to you too** (Attachment A of
  `LICENSE.OpenRAIL-M`).
- The voice styles come from speakers of LibriTTS-R (Koizumi et al., Interspeech 2023),
  [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). `LICENSES.md` lists them.
- The English pronunciation data come from the CMU Pronouncing Dictionary, Copyright (C) 1993-2015 Carnegie Mellon University.

**Changes we made:** the matrices are quantized to 4 and 8 bits, one convolution is written as a matrix product, and the voice
styles are stored as 32-bit floats (`CHANGES.txt`). The makers did not make or endorse these changes. The full texts are in
`Licenses/Blue` in the app and in `third_party/Blue/Licenses` here.

**MMS-300M forced aligner** (optional, for Word Reader), from Meta's Massively Multilingual Speech project, adapted by
Mahmoud Ashraf and converted to GGUF by yashsingh1, https://huggingface.co/yashsingh1/mms-forced-aligner-gguf, licensed
under [Creative Commons Attribution-NonCommercial 4.0 International (CC BY-NC 4.0)](https://creativecommons.org/licenses/by-nc/4.0/):
**non-commercial use only**. It is not in the app or this repository. The app downloads it, unchanged, from that page when the
user turns Word Reader on.

## 3. Voices

A voice file is a small numeric state that the model builds from a short recording of a speaker. It is not audio.
The recordings come from the Kyutai collection https://huggingface.co/kyutai/tts-voices. Kyutai cleaned some
of them (the `*_enhanced` files use ai-coustics) and computed the voice states; we converted the states to the
`.kv` file format of the engine (16-bit floats). Those are the changes. The full table, with source file and
licence per voice, is in `docs/voices.md`.

**michael** is inside the app. The others are downloaded when the user picks them. Only CC BY and CC0 voices are offered.

### VCTK voices: CC BY 4.0

michael, anna, vera, fantine, charles, paul, eponine, azelma, george, mary, jane, eve.

> Yamagishi, Junichi; Veaux, Christophe; MacDonald, Kirsten. (2019). *CSTR VCTK Corpus: English Multi-speaker
> Corpus for CSTR Voice Cloning Toolkit (version 0.92)* [sound]. University of Edinburgh. The Centre for Speech
> Technology Research (CSTR). https://doi.org/10.7488/ds/2645

Licence: [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Each voice comes from one speaker (for example
michael is speaker p360) reading sentence 23.

### alba: CC BY 4.0

Voice acting by **Alba MacKenna** (character "Casual"), released under CC BY 4.0 and distributed by Kyutai in
https://huggingface.co/kyutai/tts-voices (folder `alba-mackenna`).
Licence: [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

### marius, javert: CC0 1.0

Donated by volunteers of the [Unmute Voice Donation Project](https://unmute.sh/voice-donation) (Kyutai), released
under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/). No attribution is required. Thank you to the donors.

### bill_boerst, peter_yearsley, stuart_bell, caro_davy: CC0 1.0

From [Voice-Zero](https://github.com/OwenTyme/voice-zero) (OwenTyme), a CC0 collection of cleaned samples of
[LibriVox](https://librivox.org/) volunteer readers, whose recordings are in the public domain. No attribution is
required. Thank you to the readers:
[Bill Boerst](https://librivox.org/reader/4788), [Peter Yearsley](https://librivox.org/reader/167),
[Stuart Bell](https://librivox.org/reader/1870) and [Caro Davy](https://librivox.org/reader/10955).

### Not offered

We do not use the Kyutai voices that come from datasets with a NonCommercial licence: *cosette* (Expresso, CC BY-NC 4.0)
and *jean* (EARS, CC BY-NC 4.0).

## 4. Licence texts

### MIT License: PocketTTS.cpp

```
MIT License

Copyright (c) 2026 VolgaGerm

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### MIT License: ONNX Runtime

```
MIT License

Copyright (c) Microsoft Corporation

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### MIT License: pocket-tts

pocket-tts by Kyutai (https://github.com/kyutai-labs/pocket-tts) is licensed under the MIT License. The
repository's licence file has no copyright line; the text is the standard MIT text above.

### MIT No Attribution (MIT-0): dr_libs

```
Copyright 2023 David Reid

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
of the Software, and to permit persons to whom the Software is furnished to do
so.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### Apache License 2.0: SentencePiece

SentencePiece, Copyright Google Inc. Licence text from https://github.com/google/sentencepiece/blob/v0.2.1/LICENSE:

```

                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by Licensor and
      subsequently incorporated within the Work.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding those notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for reasonable and customary use in describing the
      origin of the Work and reproducing the content of the NOTICE file.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

   8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License. However, in accepting such obligations, You may act only
      on Your own behalf and on Your sole responsibility, not on behalf
      of any other Contributor, and only if You agree to indemnify,
      defend, and hold each Contributor harmless for any liability
      incurred by, or claims asserted against, such Contributor by reason
      of your accepting any such warranty or additional liability.

   END OF TERMS AND CONDITIONS

   APPENDIX: How to apply the Apache License to your work.

      To apply the Apache License to your work, attach the following
      boilerplate notice, with the fields enclosed by brackets "[]"
      replaced with your own identifying information. (Don't include
      the brackets!)  The text should be enclosed in the appropriate
      comment syntax for the file format. We also recommend that a
      file or class name and description of purpose be included on the
      same "printed page" as the copyright notice for easier
      identification within third-party archives.

   Copyright [yyyy] [name of copyright owner]

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
```
