# Starfield

A macOS screen saver that flies you through the stars, in the spirit of the
classic Mac screen savers, but with more to see along the way.

The ship starts in the outer solar system, falls past the Sun, and flies
between real, named stars. Every few minutes it warps out to generated deep
space, where it comes across nebulae, comets, asteroid fields and black holes,
and later returns to a different part of the real sky. About half the stars it
visits have a giant planet, often ringed. The journey carries on from one
session to the next, on a new route each night.

![A black hole, its disk bent over and under its shadow](Resources/Saver/thumbnail@2x.png)

## Install

1. Download `Starfield-<version>.zip` from the
   [latest release](../../releases/latest) and unzip it.
2. Double-click **Starfield.saver**. System Settings asks whether to install it
   for you or for all users.
3. In System Settings › Screen Saver, choose **Starfield**. Click **Options…**
   to change it.

Releases are signed with a Developer ID and notarized by Apple. Starfield
needs macOS 14 Sonoma or later and runs natively on Apple silicon and Intel
Macs. To remove it, Control-click it in the screen saver list and choose
**Delete "Starfield"**.

### Updating

Screen savers don't update themselves. When a newer version is out, the
Options sheet shows a **Version x.y.z is available** link to the download;
install it the same way, and it replaces the old one. Then quit and reopen
System Settings so the new version loads.

If the old version still shows, log out and back in (or restart your Mac).
macOS keeps a screen saver loaded in the background, and quitting System
Settings doesn't always unload it.

To get an email for each new release, click **Watch › Custom › Releases** at
the top of this page (you need a GitHub account).

## Options

| Option | Choices |
| --- | --- |
| Style | **Cinematic** (colored stars, glow, streaks and every sight) or **Classic** (white dots on black) |
| Sights | **Fewer**, **Normal** or **More** nebulae, comets, asteroid fields, black holes and planets |
| Deep space | **Less**, **Balanced** or **More** time in generated deep space, versus among real stars |
| Captions | Off by default. Names each star, planet and sight as the ship passes |
| Journey | How far the journey has come, and **Start a New Journey…** to set out from the Sun again |

Each time Options opens, it asks GitHub for the latest release. The request
carries nothing but Starfield's version number, and the screen saver never
checks while it's running.

## Features

- **Cinematic style:** stars colored by surface temperature (blackbody), with
  soft glow, gentle twinkle, and motion streaks that taper from head to tail.
- **Classic style:** white dots on black that grow as they approach.
- **Ship's windows:** with more than one display, each display looks out a
  different side of the same ship. The main display faces forward, and
  displays to its left and right look sideways, with edges lined up.
- **The real night sky:** 109,401 real stars with their true positions,
  brightness and colors, from the HYG database. At the start you see the
  constellations as they appear from Earth, and they shift as you travel.
  Trips go between named stars such as Sirius, Vega or Altair. Each star
  grows from a point into a disc with a corona, and the view turns toward it as
  you sweep past.
- **Deep space:** between visits to the real sky, the ship flies through
  generated regions, each with its own color and density.
- **Nebulae:** glowing clouds of gas with wisps, filaments and dark lanes of
  dust, in the colors of real emission nebulae. The ship flies right through
  them.
- **Comets:** a bright head with a straight, streaming blue gas tail and a
  broader, curved dust tail. Sometimes the ship passes the head, sometimes it
  flies through the tail.
- **Asteroid fields:** long bands of tumbling, lumpy rocks lit from one side,
  which the ship flies down the middle of.
- **Black holes:** a glowing accretion disk seen nearly edge-on, its far
  side bent up over the shadow and down beneath it, with the side turning
  toward you brighter. The stars behind are bent into arcs and an Einstein
  ring. The ship slows as it nears and passes just beside the disk. The disk
  is ray-traced along curved light paths, and the starlight is bent with the
  lens equation.
- **Ringed planets:** about half the stars have a giant planet with cloud
  bands, and most have rings. The ship visits the planet first, seeing it
  partly lit with its star beside it, slows to watch it grow, then sweeps
  past and on to the star. The rings and the planet shadow each other.
- **A flight that changes:** the ship cruises, banks into turns, climbs and
  dives, speeds up, and drifts with a slow roll and a sideways slide. It eases
  between maneuvers with momentum rather than snapping.
- **Warp jumps** link the real sky and deep space. A glow gathers ahead and
  the stars stretch into streaks as the view widens, then hyperspace, then a
  burst of light as the ship arrives. Coming home, it drops out of hyperspace
  with a named star dead ahead.
- **A journey that continues:** the screen saver remembers how far the ship
  has come and which stars it has visited. The first session starts at the
  Sun; each later one drops out of hyperspace near the last star visited and
  carries on, favoring stars it hasn't seen. The route is new each night (a
  night runs from noon to noon) and differs from session to session.
- **Captions (optional, off by default):** a quiet line of text in the lower
  left of the main display names each star as the ship heads for it (its
  constellation, distance from the Sun and kind of star), each planet, region
  and sight, and opens each session with how far the journey has come.
- Rendered with Metal and paced by each display's own refresh rate, including
  ProMotion. A frame takes 0.6–1.5 ms of GPU time on a 6K display, and about
  3 ms inside a nebula or near a black hole.

Nebulae, comets, asteroids, planets and black holes appear in the Cinematic
style only; Classic stays plain.

## Building from source

Needs Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`). Shaders are compiled at runtime from source, so
Xcode's optional Metal Toolchain isn't needed.

```sh
scripts/build.sh            # Debug build of Starfield.saver and Starfield Preview.app
scripts/build.sh Release    # universal (Apple silicon + Intel) build
scripts/install.sh          # build and copy Starfield.saver to ~/Library/Screen Savers
```

After reinstalling, quit and reopen System Settings so the new version loads.

### Making a release

```sh
scripts/release.sh                  # universal build, Developer ID signature, notarization
scripts/release.sh --skip-notarize  # signed only, for a quick check
```

The release goes to `build/dist/Starfield-<version>.zip` with its SHA-256.
The version comes from `MARKETING_VERSION` in `project.yml`.

#### Signing and notarization setup

Releases need two things on the Mac that builds them, set up once:

1. **A Developer ID Application certificate** in your login keychain. Create
   it at [developer.apple.com](https://developer.apple.com/account/resources/certificates/list)
   or in Xcode › Settings › Accounts › Manage Certificates. Check it with:

   ```sh
   security find-identity -v -p codesigning | grep "Developer ID Application"
   ```

2. **A `starfield-notary` keychain profile** for Apple's notary service. Create
   an app-specific password at [account.apple.com](https://account.apple.com) ›
   Sign-In and Security › App-Specific Passwords, then run this in Terminal
   (it prompts for the password):

   ```sh
   xcrun notarytool store-credentials starfield-notary --apple-id <you@example.com> --team-id <TEAMID>
   ```

   `notarytool` checks the credentials with Apple before saving them. To
   confirm the profile works later:

   ```sh
   xcrun notarytool history --keychain-profile starfield-notary
   ```

The credentials live only in your keychain. Nothing in this repository holds
them, and `scripts/release.sh` refers to the profile by name only. Set
`STARFIELD_SIGNING_IDENTITY` or `STARFIELD_NOTARY_PROFILE` to use a different
certificate or profile.

## Preview app

`Starfield Preview.app` runs the same renderer in a window, which is faster
for development than going through System Settings.

| Shortcut | Action |
| --- | --- |
| ⌘1 / ⌘2 | Cinematic / Classic |
| ⌘[ / ⌘0 / ⌘] | Look left / forward / right |
| ⌘J | Warp now (to deep space, or back home) |
| ⌘N | Next maneuver, or next star |
| ⌘E | Show a set piece (warps to deep space first if needed) |
| ⌘P | Planet at every star (on/off) |
| ⌘T | Captions (on/off) |
| ⌘R | New session (as if the screen saver stopped and started) |
| ⌃⌘F | Full screen |

The window title shows where the ship is headed, or the deep-space region,
maneuver and any set piece ahead.

The app can also render a single frame to a PNG without opening a window:

```sh
preview="build/Debug/Starfield Preview.app/Contents/MacOS/Starfield Preview"
"$preview" --snapshot frame.png --time 8 --style cinematic --size 1920x1080 --look right
"$preview" --snapshot warp.png --time 10 --warp 5    # 5 s into a jump started at 10 s
"$preview" --snapshot frame.png --size 6016x3384 --bench   # median GPU time over 60 frames
"$preview" --snapshot nebula.png --encounter nebula --after 12  # 12 s after finding one
"$preview" --snapshot comet.png --encounter comet --seed 6      # a different flight
"$preview" --snapshot planet.png --time 50 --planets           # every star has a planet
"$preview" --snapshot hole.png --encounter blackHole --after 18
"$preview" --snapshot hole.png --hole 3,30   # test black hole: 3° above its disk, 30 Schwarzschild radii away
"$preview" --snapshot cap.png --time 21 --captions  # draw the current caption too
"$preview" --trace 0 600 --captions-only            # list the captions of a flight
"$preview" --trace 0 120 --captions-only --resume Vega  # a later session, picking up near Vega
"$preview" --schedule                                 # list the upcoming maneuvers
"$preview" --trace 40 60    # each frame from 40 to 60 s: where nearby stars appear (--quat, --speed add more)
"$preview" --snapshot f.png --time 40 --frames 120  # 120 consecutive frames: f-0000.png …
```

To record the live app's frame timing, start it with `STARFIELD_FRAME_LOG=/path/to/log.txt`.

A flight is chosen from a seed, so the same options always render the same frame.

## Project layout

| Path | Contents |
| --- | --- |
| `project.yml` | XcodeGen spec; generates `Starfield.xcodeproj` |
| `Sources/Shared` | Renderer, shaders, star catalog, navigator, flight director, set pieces, planets, journey, captions, regions, settings |
| `Resources/Catalog` | Real star catalog (CC BY-SA 4.0, derived from HYG) |
| `Resources/Saver` | Thumbnail for System Settings' screen saver list |
| `Sources/Saver` | `ScreenSaverView` subclass, Options sheet and update check |
| `Sources/Preview` | Preview app and snapshot mode |
| `scripts` | Build, install and release scripts; `make-catalog.py` rebuilds the star catalog |

### Notes on the macOS screen saver host

Third-party screen savers run inside Apple's `legacyScreenSaver` process,
which has long-standing bugs. Starfield works around them:

- `stopAnimation()` is often not called when the screen saver ends. Starfield
  also listens for the `com.apple.screensaver.willstop` notification and stops rendering.
- Old view instances are never released, and each session adds more. When a
  new instance starts on a display, older ones on that display stop rendering.
- The host process can outlive a session, so a new session starts whenever
  drawing resumes after more than 30 seconds idle. The journey is saved every
  20 seconds and whenever the screen saver stops.

## Star catalog

The real stars come from the [HYG Database](https://github.com/astronexus/HYG-Database)
v4.1 by David Nash, which combines the Hipparcos, Yale Bright Star and Gliese
catalogs. To rebuild `Resources/Catalog` from a newer copy:

```sh
scripts/make-catalog.py path/to/hygdata_v41.csv
```

## License

The code is MIT-licensed; see [LICENSE](LICENSE). The star catalog in
`Resources/Catalog` is derived from the HYG Database and is licensed
CC BY-SA 4.0; see [Resources/Catalog/LICENSE.md](Resources/Catalog/LICENSE.md).
