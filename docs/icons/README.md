# Pocket Reader icons

The first [glass study](concepts/glass-waves.png) uses five frosted bars on graphite. The solid centres keep the wave visible at small sizes. The menu shows the same wave when idle, a denser wave while speaking, pause bars when paused, three dots while loading and a slashed wave when unavailable.

Import the two 1024 × 1024 SVGs in `source/` into Icon Composer in numeric order, back to front. Keep the background full bleed. The [PNG](AppIcon.png) includes the macOS inset, mask and shadow for the static ICNS. The build copies `Resources/AppIcon.icns` and the menu templates before signing.

## Menu bar

Use `idle`, `speaking`, `paused`, `loading` or `unavailable` (server down). All templates use a 22 × 16 pt canvas so state changes keep the same width.

```swift
import AppKit

func menuImage(_ name: String) -> NSImage? {
    guard let url = Bundle.main.url(forResource: name, withExtension: "svg",
                                    subdirectory: "MenuBar"),
          let image = NSImage(contentsOf: url) else { return nil }
    image.isTemplate = true
    return image
}
```

Pass the result to SwiftUI's `Image(nsImage:)` and keep the system symbol as a fallback. The [light](preview/light.png) and [dark](preview/dark.png) previews show the bundled glyphs enlarged and at menu size.
