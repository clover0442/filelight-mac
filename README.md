# Annulus

Annulus shows where your disk space goes, drawn as a set of concentric, segmented rings.
Each ring is one folder level deeper; each segment's angle is its share of the folder you are
looking at. It is a native macOS port of [KDE's Filelight](https://apps.kde.org/filelight),
rewritten in Swift and SwiftUI, under its own name so it isn't mistaken for KDE's app. It is not
affiliated with KDE (see [NOTICE.md](NOTICE.md)).

> **Status:** alpha. Test builds are on the
> [Releases](https://github.com/clover0442/filelight-mac/releases) page; each one's notes say
> what hasn't been tested yet. You can also build from source.

## Requirements

- macOS 14 Sonoma or later, on Apple silicon or Intel. The app is a single Universal binary.
  (macOS 27 runs on Apple silicon only, so Intel Macs are supported up to macOS 26 Tahoe.)
- To build: Xcode 26 or later, and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
  (`brew install xcodegen`). On an Intel Mac, Homebrew no longer has a ready-made build and
  compiles XcodeGen from source, which takes several minutes; the `xcodegen.zip` on XcodeGen's
  releases page avoids that.

## Build from source

```bash
git clone https://github.com/clover0442/filelight-mac.git
```

```bash
cd filelight-mac && make build
```

The app is written to `build/DerivedData/Build/Products/Release/Annulus.app`. Copy it to
`/Applications`. `make run` builds and opens it, and `make test` runs every test suite.
`make project` only generates `Annulus.xcodeproj`, for working in Xcode.

## Installing a downloaded build

Releases are not notarised, because the project has no paid Apple Developer membership.
The first time you open a downloaded copy, macOS blocks it:

1. Open Annulus once and dismiss the warning.
2. Open **System Settings › Privacy & Security**, scroll down, and click **Open Anyway** next to
   the message about Annulus.
3. Confirm with your password or Touch ID.

On macOS 15 and later, Control-clicking the app and choosing Open no longer bypasses the
warning; use the steps above. Alternatively, remove the quarantine flag after copying the app
to `/Applications`:

```bash
xattr -dr com.apple.quarantine /Applications/Annulus.app
```

## Full Disk Access

macOS protects some folders (Mail, Safari, other apps' containers, Time Machine settings) even
from apps you run yourself. Without Full Disk Access those folders are skipped and Annulus
lists them as "couldn't be read". To grant it, open **System Settings › Privacy & Security ›
Full Disk Access**, turn on Annulus, and rescan. Annulus offers a shortcut to that pane.

Builds made with `make build`, and the alpha releases so far, are signed ad hoc. macOS ties
Full Disk Access to that signature, so you need to grant access again after each rebuild or
update.

## Using it

- Click a folder segment to zoom into it; click the centre to go back up.
- Click a file segment to select it; double-click to open it. Right-click any segment for
  Show in Finder, Quick Look, Copy Path, Move to Trash and more.
- With the map focused, the arrow keys move between segments, Return zooms in or opens, and
  Space shows Quick Look.
- Hover over a segment for its size and item count.
- The inspector (⌥⌘I) lists the folder's contents by size. Select several items there with ⌘ or
  ⇧ to move them to the Trash, copy their paths or preview them together.
- With VoiceOver, the map's segments are listed as elements, and the first ring is available as
  an Audio Graph.
- Make the window bigger to see more detail; add or remove rings with ⌘+ and ⌘−.
- Drop a folder on the window or the Dock icon, use **Services › View Disk Usage Statistics**
  in Finder, or run `open -a Annulus ~/Some/Folder`.

## How sizes are counted

Annulus counts the space files take on disk (allocated size), like `du`, so sparse files count
only what is stored. Hard links are counted once. Like KDE's Filelight, it does not count the
space folders themselves take, so totals can be a little below `du -sk`. iCloud files that are
not downloaded count as zero and are never downloaded by a scan. Unmodified APFS clones (from
Finder's Duplicate or `cp -c`) share their storage, so they are counted once, like hard links;
the other copies show as zero, and totals can be below Finder's. A clone that has since been
edited counts in full, because macOS doesn't report which blocks it still shares. Scanning the
startup disk does not count the Data volume twice through its firmlinks.

## Project layout

| Path | Contents |
|---|---|
| `App/` | The SwiftUI app |
| `Packages/FilelightCore/` | Scanner, file tree, ring layout and colours, ported from Filelight; no UI, also builds on Linux |
| `Tools/reference-layout/` | Upstream's layout code with Qt removed, used to generate the golden test files |
| `project.yml` | XcodeGen spec for `Annulus.xcodeproj` |
| `docs/spikes.md` | Platform checks that need real hardware |

## Licence

GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL, like upstream; see `LICENSES/`.
Based on KDE's Filelight by Max Howell, Martin Sandsmark, Harald Sitter and contributors.
