# The library window

Written in [Blood](https://blood-lang.org) and drawn with its `ui` package. Swift owns the window and the state
([CONTRACT.md](CONTRACT.md)); this library draws and reports what the user did, through
[the C interface](c/include/pocket_reader_ui.h). `scripts/build-ui.sh` builds it.

- `src/`: `exports.blood` holds the `pr_*` functions, `page.blood` the text, `window.blood` everything else that shows.
- `native/pr_host.m`: draws Blood's frame into the app's `CAMetalLayer`, decodes covers, calls back into Swift.
- `harness/`: `fixtures.py` writes the scenes; `drive.m` loads the library and takes pictures (`snap`), checks behaviour
  through the C interface (`check`) or measures (`bench`).

`blood check` runs anywhere. The tests and the library need a Mac.

```sh
scripts/build-ui.sh
(cd ui && blood test)
python3 ui/harness/fixtures.py build/fx some-cover.png
clang -O2 -fobjc-arc -I ui/c/include ui/harness/drive.m -framework AppKit -framework QuartzCore -framework Metal \
  -framework ImageIO -framework UniformTypeIdentifiers -framework CoreGraphics -o build/drive
build/drive build/ui/libpocket_reader_ui.dylib build/fx check
build/drive build/ui/libpocket_reader_ui.dylib build/fx snap reading.png reading 1100x700 dark
build/drive build/ui/libpocket_reader_ui.dylib build/fx bench
```

`bench` prints: name, ticks, main-thread CPU ms per tick (median, p95, p99, mean), frames drawn, CPU ms per tick over
all threads.

Good to know:

- It is a dylib because Blood refuses a static library for a package that links frameworks.
- `ui` has no public way to draw into a layer it didn't make, so a small hidden Blood window measures the text and
  steps the scene, and `pr_host.m` renders it. That second renderer costs memory.
- `ui` blends in linear light: see-through inks are mixed in sRGB first (`over` in `window.blood`).
- Blood is a public pre-alpha. The version is pinned in `package.blood`; read its changelog before raising it.
