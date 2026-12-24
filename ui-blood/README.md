# The library window in Blood

An experiment: `ui/` (Rust, drawn with Rune) written again in [Blood](https://blood-lang.org) 0.0.22, behind the same
C interface (`ui/c/include/pocket_reader_ui.h`, `ui/CONTRACT.md`). The app still builds and ships the Rust one.

- `src/`: the port. `exports.blood` holds the `pr_*` functions, `page.blood` the text, `window.blood` the rest.
- `native/pr_host.m`: draws Blood's frame into the app's `CAMetalLayer`, decodes covers, calls back into Swift.
- `harness/`: `fixtures.py` writes the scenes of `ui/src/fixtures.rs`; `drive.m` loads either library and takes
  pictures (`snap`), checks behaviour through the C interface (`check`) or measures (`bench`).

## Build and test (macOS 15 or later, from this directory)

```sh
blood pkg fetch
blood test
mkdir -p ../build/ui-blood
blood build pr --release --emit cdylib -o ../build/ui-blood/libpocket_reader_ui.dylib

python3 harness/fixtures.py ../build/fx some-cover.png
clang -O2 -fobjc-arc -I ../ui/c/include harness/drive.m -framework AppKit -framework QuartzCore -framework Metal \
  -framework ImageIO -framework UniformTypeIdentifiers -framework CoreGraphics -o ../build/drive
../build/drive ../build/ui-blood/libpocket_reader_ui.dylib ../build/fx check
../build/drive ../build/ui-blood/libpocket_reader_ui.dylib ../build/fx bench
```

`bench` prints: name, ticks, main-thread CPU ms per tick (median, p95, p99, mean), frames drawn, CPU ms per tick over
all threads. To compare, link the Rust `.a` into a dylib with the same exports.

## What differs from the Rust window

- Only a dylib: Blood refuses a static library for packages that link frameworks. It needs macOS 15; the app supports 14.
- Right-to-left text isn't handled.
- Titles on plain covers aren't bold (a font loaded from a file ignores the weight).
- SF Symbols stand in for Rune's glyphs, the serif sets a little narrower, so lines can break elsewhere.
- No rubber band at the ends of the page.
- A second, hidden Blood window measures text, which costs memory.
- Blood is a public pre-alpha: expect the language and its `ui` package to change.
