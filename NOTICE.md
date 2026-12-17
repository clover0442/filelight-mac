# Notice

Annulus is a macOS port of [Filelight](https://apps.kde.org/filelight), a KDE application.
It is not affiliated with or endorsed by KDE e.V. or the Filelight maintainers.

## Origin

The history of this repository starts from KDE Filelight `master` at commit
`bc88bb045b312ae97672a823eb54923d83f10fba` (tagged `kde-upstream-base` locally).
The Qt and KDE Frameworks code was then removed and the application was reimplemented in Swift
for macOS. Parts that follow upstream's logic closely carry upstream's copyright lines and licence:

| This port | Upstream source |
|---|---|
| `Packages/FilelightCore/Sources/FilelightCore/Tree/` | `src/fileTree.h`, `src/fileTree.cpp` |
| `Packages/FilelightCore/Sources/FilelightCore/Scan/` | `src/localLister.cpp`, `src/posixWalker.cpp`, `src/directoryEntryListing.h` |
| `Packages/FilelightCore/Sources/FilelightCore/Cache/` | `src/scan.cpp` (`ScanManager`) |
| `Packages/FilelightCore/Sources/FilelightCore/Layout/` | `src/radialMap/map.cpp` |
| `Packages/FilelightCore/Sources/FilelightCore/Color/` | `src/radialMap/map.cpp` (`colorise`) |
| `Tools/reference-layout/reference_layout.cpp` | `src/radialMap/map.cpp`, with Qt types replaced |
| `Packages/FilelightCore/Tests/` | `autotests/` |

The upstream translations in `po/` are kept for a later pass that adapts them to the Mac app's
strings: only 9 of its 119 strings match an upstream string exactly today.

## Upstream authors

- Max Howell: original author
- Martin Sandsmark: maintainer
- Laurent Montel: maintainer
- Harald Sitter: QtQuick port

With thanks to Lukas Appelhans (help and support), Steffen Gerlach (inspiration),
Mike Diehl (original documentation), and Sune Vuorela and Nuno Pinheiro (icon).

Copyright © 2006 Max Howell, © 2008–2014 Martin Sandsmark, © 2017–2022 Harald Sitter,
and the other contributors recorded in the Git history.

## Licence

`GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL`, the same expression as upstream.
The licence texts are in `LICENSES/`. Each source file states its licence in an SPDX header.

## Name

The app is called Annulus, not Filelight, so that it isn't mistaken for KDE's application or
taken as endorsed by KDE. The scanning and layout library keeps the name `FilelightCore`
because it is a port of Filelight's own code.
The KDE icon and artwork are not used.
