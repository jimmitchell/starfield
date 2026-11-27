# Starfield

A macOS screen saver that flies you through the stars, in the spirit of the
classic Mac screen savers, but with more to see along the way.

**Status:** step 1 of 6. You can fly through a field of stars with realistic colors,
in either the Cinematic or Classic style.

## Features

- **Cinematic style:** stars colored by surface temperature (blackbody), with
  soft glow, gentle twinkle, and motion streaks that taper from head to tail.
- **Classic style:** white dots on black that grow as they approach.
- **Ship's windows:** with more than one display, each display looks out a
  different side of the same ship. The main display faces forward, and
  displays to its left and right look sideways, with edges lined up.
- Rendered with Metal and paced by each display's own refresh rate, including ProMotion.

Planned: flight changes and warp jumps; real named stars mixed with
procedural deep space; nebulae, planets, comets and a black hole; a journey
that continues between sessions; full Options panel; signed releases.

## Requirements

- macOS 14 Sonoma or later
- To build: Xcode 16 or later, and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
  (`brew install xcodegen`)

Shaders are compiled at runtime from source, so Xcode's optional Metal Toolchain isn't needed.

## Build and install

```sh
scripts/build.sh            # Debug build of Starfield.saver and Starfield Preview.app
scripts/build.sh Release    # universal (Apple silicon + Intel) build
scripts/install.sh          # build and copy Starfield.saver to ~/Library/Screen Savers
```

Then choose **Starfield** in System Settings › Screen Saver. To pick a style, click **Options…**.
After reinstalling, quit and reopen System Settings so the new version loads.

## Preview app

`Starfield Preview.app` runs the same renderer in a window, which is faster
for development than going through System Settings.

| Shortcut | Action |
| --- | --- |
| ⌘1 / ⌘2 | Cinematic / Classic |
| ⌘[ / ⌘0 / ⌘] | Look left / forward / right |
| ⌃⌘F | Full screen |

It can also render a single frame to a PNG without opening a window:

```sh
"build/Debug/Starfield Preview.app/Contents/MacOS/Starfield Preview" \
    --snapshot frame.png --time 8 --style cinematic --size 1920x1080 --look right
```

## Project layout

| Path | Contents |
| --- | --- |
| `project.yml` | XcodeGen spec; generates `Starfield.xcodeproj` |
| `Sources/Shared` | Renderer, shaders, star generation, flight, settings |
| `Sources/Saver` | `ScreenSaverView` subclass and Options sheet |
| `Sources/Preview` | Preview app and snapshot mode |
| `scripts` | Build and install scripts |

### Notes on the macOS screen saver host

Third-party screen savers run inside Apple's `legacyScreenSaver` process,
which has long-standing bugs. Starfield works around them:

- `stopAnimation()` is often not called when the screen saver ends. Starfield
  also listens for the `com.apple.screensaver.willstop` notification and stops rendering.
- Old view instances are never released, and each session adds more. When a
  new instance starts on a display, older ones on that display stop rendering.

## License

MIT. See [LICENSE](LICENSE).
