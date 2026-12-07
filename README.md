<p align="center"><img src="Design/icon.png" width="160" alt="Boarding Pass icon"></p>

# Boarding Pass

A small native macOS app that tests SD cards and USB drives for fake capacity
and bad sectors with [F3](https://github.com/AltraMayor/f3) (Fight Flash Fraud),
with no Terminal needed. It writes test data to the drive's free space, remounts
it, reads everything back, and shows **PASS / FAIL / NEED TESTING**.

## Download and install

You need a Mac with macOS 13 Ventura or later, Apple Silicon or Intel.
F3 is built in, so you don't need Homebrew or Terminal.

1. Open the **[latest release](https://github.com/cmulia/Boarding-Pass/releases/latest)**.
2. Under **Assets**, click **`Boarding-Pass-<version>.pkg`**. It downloads to
   your **Downloads** folder.
3. Double-click the downloaded `.pkg`. The installer opens.
4. Click **Continue**, then **Install**. Enter your Mac password or use
   Touch ID when asked, then click **Close**. macOS may offer to move the
   installer to the Bin (Trash); that's fine.
5. Open **Boarding Pass** from **Applications**, Launchpad or Spotlight
   (⌘-Space, type "Boarding Pass").

The installer is signed and notarized by Apple, so macOS opens it without a
security warning. If you ever see "Apple could not verify…", you didn't get it
from the Releases page above. Delete that copy.

## Test a card or drive

1. Plug in the SD card or USB drive.
2. In Boarding Pass, click **Choose drive…**. In the window that opens, select the
   card (it appears under **Locations** in the sidebar), then click **Select drive**.
3. Check the drive name and size. Optionally type an asset ID (such as `SD-07`) to
   label the log.
4. Optionally tick **Erase and format the whole drive first** and choose exFAT, FAT32
   or Mac OS Extended. This **deletes everything** on the drive and then tests its
   full capacity. You'll be asked to confirm.
5. Click **Start test** (or **Erase and Test…**). Don't unplug the drive until it
   finishes. Large cards can take a few hours.
6. Read the result: **PASS**, **FAIL** (fake or faulty: don't use it) or
   **NEED TESTING** (the test couldn't finish cleanly: run it again).
   **Remove test files…** deletes the test data from the drive.

The first time, macOS may ask whether Boarding Pass may access your Desktop folder
and removable volumes. Click **Allow**: it saves logs to the Desktop and needs the
drive to test it. Logs and a running `f3_results.csv` are saved to
`~/Desktop/F3 Logs`.

> ⚠️ Back up anything on the drive first. Without erasing, F3 only fills *free*
> space, but a fake or failing card can still lose data.

**To uninstall,** drag **Boarding Pass** from Applications to the Bin (Trash). Delete
`~/Desktop/F3 Logs` too if you don't need the logs.

## Developing

Open `BoardingPass.xcodeproj` in Xcode and press **⌘R** to run or **⌘U** to test.

The first build downloads and checksum-verifies the F3 10.0 and
argp-standalone sources, then builds universal `f3write`/`f3read` into
`build/f3-cache`. This takes a few seconds. Later builds reuse the cache. Debug
builds are signed to run locally, so no certificate is needed.

| Path | What it is |
|---|---|
| `BoardingPass/BoardingPassApp.swift` | App entry point, window, quit guard while a test runs |
| `BoardingPass/Views/ContentView.swift` | SwiftUI screens: start → confirm → running → result |
| `BoardingPass/Engine/TestSession.swift` | The test workflow: write, remount, verify, logs, CSV, cleanup |
| `BoardingPass/Engine/System.swift` | Running `diskutil`, and `VolumeGuard`, the safety checks that refuse anything but an external/removable volume |
| `BoardingPass/Engine/F3Parse.swift` | Pure parsing and verdict logic (unit-tested) |
| `BoardingPassTests/` | Unit tests plus real F3 and diskutil output fixtures |
| `scripts/build-f3.sh` | Builds and caches the bundled F3 tools (Xcode runs it in the *Embed F3 tools* phase) |
| `scripts/release.sh` | Builds a signed, notarized installer `.pkg` |
| `Design/icon.svg` | App icon source. Run `scripts/render-icon.sh` after editing it (needs `brew install librsvg`) |

Safety rules the app enforces before writing anything:

- It must be the top level of a mounted volume under `/Volumes`.
- The volume must be writable.
- The volume must sit on an external physical disk or the built-in SD slot.

The device ID and volume UUID are re-checked before every step, including
across the remount. The app refuses to start if an old `Boarding-Pass-Work` folder
exists. Cleanup removes only the `NNN.h2w` files from the current run.

Erasing is off by default and has extra rules:

- It's only offered when the volume sits on exactly one physical disk.
- That disk must be external+physical or the built-in SD slot, and never the startup disk.
- The chosen volume is re-verified before the erase, and the new volume must pass the same checks before testing.
- A separate confirmation lists every volume that will be deleted.

## Releasing

One-time setup, with an Apple Developer Program membership:

1. **Certificates:** *Developer ID Application* and *Developer ID Installer*,
   installed in the login keychain. Create them in Xcode → Settings → Accounts
   → Manage Certificates, or at developer.apple.com.
2. **Notary credentials:** create an app-specific password at
   [account.apple.com](https://account.apple.com), then run:
   ```bash
   xcrun notarytool store-credentials BoardingPass --apple-id "YOUR_APPLE_ID" --team-id "YOUR_TEAM_ID"
   ```

To ship a version, bump **Version** (and **Build**) in the BoardingPass target's
General tab, then run:

```bash
scripts/release.sh
```

The script builds Release (universal) and signs with Developer ID plus the
hardened runtime. It wraps the app in a signed `.pkg` that installs to
/Applications, notarizes it, staples the ticket, and runs a Gatekeeper check.
Upload `dist/Boarding-Pass-<version>.pkg` to a GitHub Release, together with the
`f3-*.tar.gz` and `argp-*.tar.gz` source archives the script puts next to it
(the GPL requires the bundled F3 source to be available alongside the app).
`LOCAL=1 scripts/release.sh` makes an unsigned local test package instead.

## Credits and license

Made by **Chris Mulia**.

The actual testing is done by **[F3](https://github.com/AltraMayor/f3)**
(Fight Flash Fraud), created by **Michel Machado** ([AltraMayor](https://github.com/AltraMayor))
with contributions from the F3 community. Thank you!

Boarding Pass is free software, licensed under the **GNU General Public License
v3.0** (see [`LICENSE`](LICENSE)). You may use, change and share it under those
terms. It comes with no warranty.

The app bundles unmodified **F3 10.0** by Michel Machado and contributors,
licensed **GPL-3.0**. Source: <https://github.com/AltraMayor/f3/tree/v10.0>.
It also bundles **argp-standalone 1.5.0** (LGPL), statically linked into the F3
tools. Source: <https://github.com/argp-standalone/argp-standalone/tree/1.5.0>.
F3's license and a third-party notice are included in the app at
`Contents/Resources/F3-LICENSE.txt` and `THIRD-PARTY-NOTICES.txt` (all credits and licenses).

Boarding Pass only runs `f3write`/`f3read` as separate programs; it does not
contain or link F3 code. Boarding Pass is not affiliated with the F3 project.
