# Platform spikes

Checks that need real Macs. Each has a procedure, what result decides what, and a place for the
outcome. CI covers what it can (marked); the rest needs the Apple silicon and Intel machines.

## (a) Listing throughput: `getattrlistbulk` versus `readdir` + `fstatat`

*Decides:* whether the bulk lister stays the default.

1. In Terminal, from the repository:
   ```bash
   swift run --package-path Packages/FilelightCore -c release filelight-bench ~ --lister bulk --repeat 4
   ```
   ```bash
   swift run --package-path Packages/FilelightCore -c release filelight-bench ~ --lister posix --repeat 4
   ```
2. Ignore the first run (cold cache); compare wall time, and check the totals match.
3. Compare with `/usr/bin/time du -sk ~` (the plan's exit criterion: no slower than `du`). The
   bench total excludes folders' own blocks (as upstream), so it can be slightly below `du`.

*Outcome on macOS:* not run yet.

*Linux data point (development container, POSIX lister, 4 threads, `/usr`, 93,636 entries):*
cold 0.83 s, warm 0.08 s; 51 bytes of tree storage per entry (target: at most 64); total
5,007,636 KiB against `du -sk` 5,046,736 KiB, where the 39,100 KiB gap is the folders' own
blocks (39,052 KiB measured with `find -type d -printf %k`).

## (b) APFS clones and `ATTR_CMNEXT_PRIVATESIZE`

*Decides:* whether clones can be counted once.

`Tools/spikes/clone_private_size.c` writes a 64 MiB file, clones it with `clonefile`, rewrites
the clone's first 8 MiB, and after each step prints both files' allocated size, private size,
clone ID and clone count from `getattrlist` and from `getattrlistbulk`. CI runs it on every macOS
runner (step "Spike (b)", reported as a notice), since the runners' disks are APFS. To run it on
a Mac:

```bash
clang -Wall -O1 -o /tmp/clone_private_size Tools/spikes/clone_private_size.c && /tmp/clone_private_size /tmp/clone-spike
```

Expected if usable: private size near 0 for both files right after cloning, and near 8 MiB for
both after the rewrite.

*Outcome (CI, December 2026; identical on `macos-26-intel` and `macos-15-intel`, APFS):*

| Step | a: private | b: private | Clone IDs | Clone count |
|---|---|---|---|---|
| 64 MiB file a | 64 MiB | | | 1 |
| b cloned from a | 0 | 0 | same | 2 each |
| b's first 8 MiB rewritten | 8 MiB | 8 MiB | different | 1 each |

`getattrlist` and `getattrlistbulk` agree, so the bulk lister can read these attributes in the
same call it already makes. What that allows:

- **Pure clones can be counted once**, like hard links: files with a clone count above 1 and
  the same clone ID on the same device share all their blocks.
- **Partly rewritten clones cannot.** Once a clone diverges, both files get their own clone ID
  and a count of 1, and the blocks they still share (56 MiB here) belong to neither file's
  private size. Counting allocated size over-counts them (as Finder and `du` do); counting
  private size would drop them entirely.
- **Private size is still useful on its own:** it is the space that deleting the file frees,
  which is worth showing in the inspector next to its size.

*Decision:* unmodified clones count once. The bulk lister asks for `ATTR_CMNEXT_CLONEID` and
`ATTR_CMNEXT_CLONE_REFCNT` (not the private size, which could be costly to compute for every
file), and the scan counts the first file of each clone group in full and the others as zero,
flagged `sharedClone` so the inspector can say why. A kernel that rejects these attributes with
EINVAL gets the old request for the rest of the scan. Edited clones count in full.

## (c) Dataless files are never downloaded

*Decides:* that the per-thread `IOPOL_MATERIALIZE_DATALESS_FILES_OFF` policy is enough.

1. In iCloud Drive, choose **Remove Download** on a large folder.
2. Scan iCloud Drive (`~/Library/Mobile Documents`), watching **Activity Monitor › Network** and
   the cloud icons in Finder.
3. Expected: no downloads; the folder's files show as not downloaded and count zero.

*Outcome:* not run yet.

## (d) Full Disk Access across updates with a self-signed certificate

*Decides:* whether release builds signed with one self-signed certificate keep Full Disk Access
after an update. Ad-hoc signatures do not (TCC records the code hash).

The certificate isn't tied to the app's name, so the spike can run now. Full Disk Access is
tied to the bundle ID and the certificate, though: settle the name and bundle ID before the
first release, because changing either afterwards makes every user grant access again.

1. In **Keychain Access › Certificate Assistant › Create a Certificate…**, name it (for example
   "Annulus Release"), choose Identity Type **Self Signed Root** and Certificate Type **Code
   Signing**, and tick **Let me override defaults** to set the validity period to 3650 days. The
   default is one year, and a renewed certificate is a new identity.
2. Build, sign and install build 1:
   `make build`, then
   `codesign --force --options runtime --sign "Annulus Release" build/DerivedData/Build/Products/Release/Annulus.app`,
   and copy the app to `/Applications`.
3. Open it, grant Full Disk Access in **System Settings › Privacy & Security › Full Disk
   Access**, and scan `~/Library/Mail` (it should have no unreadable folders).
4. Change something small (any string), build and sign build 2 the same way, replace the copy
   in `/Applications`, open it and scan `~/Library/Mail` again.
5. Compare `codesign -d -r- /Applications/Annulus.app` for both builds: the designated
   requirement should be the same.

If build 2 still reads `~/Library/Mail` without a new grant, the certificate works. Export it for
the release workflow:

1. In Keychain Access, under **My Certificates**, Control-click the certificate (it must show
   its private key), choose **Export**, and save `Annulus Release.p12` with a strong password.
2. Add it as the two repository secrets `release.yml` reads, with the GitHub CLI on the Mac:

```bash
base64 -i "Annulus Release.p12" | gh secret set SIGNING_CERTIFICATE_P12 --repo clover0442/filelight-mac
```

```bash
gh secret set SIGNING_CERTIFICATE_PASSWORD --repo clover0442/filelight-mac
```

   (The second command prompts for the password.) Or add them in the repository's
   **Settings › Secrets and variables › Actions**.
3. Keep the `.p12` and its password somewhere safe, such as a password manager, then delete the
   exported file. Losing the certificate means a new identity, and every user granting Full
   Disk Access once more.

*Outcome:* not run yet. If access is lost, release notes must include a re-grant step.

## (e) Platform facts

From secondary sources dated after the plan's research cut-off; confirm against Apple's
documentation and the runner images.

| Fact | How to confirm | Outcome |
|---|---|---|
| Intel Macs stop at macOS 26; macOS 27 is Apple silicon only | Apple's macOS 27 compatibility page | |
| Xcode 27 needs Apple silicon and macOS 26.6+, still builds x86_64 for targets below 27 | Xcode 27 release notes | |
| Liquid Glass SwiftUI API unchanged in macOS 27 | SDK diff of `glassEffect`, `GlassEffectContainer` | |
| `macos-26`, `macos-26-intel`, `macos-15-intel` runners exist | CI (automatic) | Confirmed December 2026. The arm64 jobs often wait, and GitHub sometimes drops them after 15 minutes ("not acquired by Runner"), which shows as cancelled |
| Xcode version on each runner | CI notice "Environment" (automatic) | `macos-26` and `macos-26-intel`: macOS 26.7.3, Xcode 26.6 (17F113), Swift 6.3.3. `macos-15` and `macos-15-intel`: macOS 15.8.3, Xcode 26.3 (17C529), Swift 6.2.4, so the app also builds and runs there |

## CI notes

- **UI tests on `macos-26-intel`.** Both UI tests failed with "process main thread busy for
  30.0s". Sampling the app during the tests (`Tools/ci/sample_app.sh`, summarised by
  `Tools/ci/main_thread_report.py`) showed the main thread inside XCUITest's own accessibility
  snapshot: AppKit fills the Apple menu's Recent Items for inspection and waits on a synchronous
  XPC reply from `iconservicesagent`. A direct icon request from `osascript` got no answer
  in 4 minutes, and `launchctl kickstart -k` on the agent then blocked for over 20 minutes. The same tests pass in 21 s on
  `macos-26` (Apple silicon), so this is a runner image defect, not the app. CI now probes
  IconServices first (`Tools/ci/check_icon_services.sh`) and skips the UI tests, with a warning,
  where it does not answer. Release build and unit tests still run there. Later the probe began
  getting answers there (in 27 s, then 3 s), yet the UI tests hung exactly as before, with the
  main thread in `-[NSMenu(Accessibility) _openForInspection:]`. A direct icon request is not
  the call that hangs, so the UI tests are now switched off for `macos-26-intel` in the CI
  matrix; `macos-15-intel` covers Intel. The probe stays for the other runners, with a 10 s limit.
- **SwiftUI Canvas aborted on `macos-15-intel`.** The empty state rendered, but the app
  crashed as soon as the map appeared: SwiftUI's Canvas draws through RenderBox, RenderBox
  loads a precompiled Metal shader archive, and Metal hit an assertion
  (`MTLLoader sliceIDForDevice`) on the runner's virtual GPU. Real Intel GPUs are probably
  unaffected, but macOS VMs could be, so the map is now drawn with Core Graphics in an
  `NSView` (no GPU needed). Avoid other RenderBox users (Canvas, `drawingGroup`, shaders) in
  views every user sees.
- **Hosted unit tests run the whole app.** `AnnulusTests` uses the app as its test host, so a
  window and the sidebar exist while the model tests run.
- **Homebrew on the Intel runners.** Homebrew treats Intel macOS as Tier 3 and no longer
  builds bottles for it, so `brew install xcodegen` compiled XcodeGen from source: 5 to 15
  minutes of every Intel job, against about 10 seconds on Apple silicon. CI downloads
  XcodeGen's own release build instead (1 second), with Homebrew as the fallback. Avoid other
  Homebrew formulae in the Intel jobs for the same reason.
- **Docker Hub from hosted runners.** Pulling `swift:6.2-noble` for the Linux job failed with
  "unauthorized: incorrect username or password" on two runs in a row, although the image is
  public. The Linux job now installs the toolchain from swift.org and checks its signature.
- **Apple silicon runner capacity.** `macos-26` and `macos-15` jobs often wait 10 minutes or
  more for a runner, and some were dropped as "not acquired by Runner". Re-running the failed
  jobs has always worked so far.
- **Window wider than a small screen on macOS 26.** On the 1024 by 768 runner display the
  window opened 1186 points wide, with the inspector off-screen. The window fitter's trace
  (`log stream --predicate 'category == "window"' --level debug`) showed SwiftUI setting that
  as the window's minimum: the sidebar (238), then the map column's minimum, which AppKit
  computes as 420 plus the 238-point strip running under the floating sidebar, then the
  inspector (290). SwiftUI reports that strip as 0 points of safe area, so the map column
  measures the sidebar instead and takes its width off its own minimum on macOS 26
  (`DetailView.minimumWidth`). The minimum is now 956 points and the window opens at
  984 by 634; macOS 14 and 15 count the sidebar once and are unchanged (862 points).
