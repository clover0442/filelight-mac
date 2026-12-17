#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
# SPDX-FileCopyrightText: 2026 Annulus contributors
#
# Checks that IconServices answers, which the UI tests need: XCUITest reads the app's
# accessibility tree, and AppKit then builds the Apple menu's Recent Items with their icons. On
# the macos-26-intel image (December 2026) iconservicesagent never replied, so every UI query
# timed out with the app's main thread waiting on it.
#
# Where IconServices works it answers in 1 or 2 seconds. A limit of 30 seconds let through a
# macos-26-intel runner whose agent took 27 seconds and then hung the UI tests the same way, so
# anything slower than 10 seconds now counts as broken.
# Exit status 0 if an icon arrives within the limit, 1 otherwise, with a notice or warning
# annotation either way.
#
# Usage: Tools/ci/check_icon_services.sh <label for the annotation>
label=${1:-IconServices}

# Asks for one icon in a separate process and kills it after $1 seconds.
icon() {
  osascript -l JavaScript \
    -e 'ObjC.import("AppKit"); $.NSWorkspace.sharedWorkspace.iconForFile("/Applications").size.width' \
    > /dev/null 2>&1 &
  local pid=$! waited=0
  while kill -0 "$pid" 2> /dev/null; do
    if [ "$waited" -ge "$1" ]; then
      kill -9 "$pid" 2> /dev/null
      return 1
    fi
    sleep 1
    waited=$((waited + 1))
  done
  wait "$pid"
}

start=$(date +%s)
if icon 10; then
  echo "::notice title=$label::IconServices answered after $(( $(date +%s) - start )) s"
  exit 0
fi
# No restart attempt: `launchctl kickstart -k` on the hung agent blocked for over 20 minutes.
pgrep -lf iconservices || true
echo "::warning title=$label::IconServices did not answer in $(( $(date +%s) - start )) s, so the UI tests were skipped on this runner (see Tools/ci/check_icon_services.sh)"
exit 1
