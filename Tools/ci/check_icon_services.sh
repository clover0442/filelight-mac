#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
# SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
#
# Checks that IconServices answers, which the UI tests need: XCUITest reads the app's
# accessibility tree, and AppKit then builds the Apple menu's Recent Items with their icons. On
# the macos-26-intel image (December 2026) iconservicesagent never replied, not even after a
# restart, so every UI query timed out with the app's main thread waiting on it.
#
# Exit status 0 if an icon arrives (possibly after restarting the agents), 1 otherwise, with a
# notice or warning annotation either way.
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
if icon 120; then
  echo "::notice title=$label::IconServices answered after $(( $(date +%s) - start )) s"
  exit 0
fi
launchctl kickstart -k "gui/$(id -u)/com.apple.iconservices.iconservicesagent" || true
sudo -n launchctl kickstart -k system/com.apple.iconservices.iconservicesd || true
if icon 120; then
  echo "::notice title=$label::IconServices answered after restarting its agents, $(( $(date +%s) - start )) s"
  exit 0
fi
echo "::warning title=$label::IconServices did not answer in $(( $(date +%s) - start )) s, so the UI tests were skipped on this runner (see Tools/ci/check_icon_services.sh)"
exit 1
