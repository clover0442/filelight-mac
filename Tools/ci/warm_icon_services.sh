#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
# SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
#
# Makes sure IconServices answers before the UI tests run. XCUITest reads the app's accessibility
# tree, which makes AppKit build the Apple menu's Recent Items with their icons; on the Intel
# runners the first icon request waited on iconservicesagent for minutes, so every UI query timed
# out with the app's main thread "busy". Reports how long the first icon took as a notice.
#
# Usage: Tools/ci/warm_icon_services.sh <label for the notice>
label=${1:-IconServices}

icon() {
  # perl's alarm survives exec, so this kills osascript after $1 seconds.
  perl -e 'alarm shift; exec @ARGV' "$1" osascript -l JavaScript \
    -e 'ObjC.import("AppKit"); $.NSWorkspace.sharedWorkspace.iconForFile("/Applications").size.width' \
    > /dev/null 2>&1
}

start=$(date +%s)
if icon 240; then
  result="answered"
else
  pgrep -lf iconservices || true
  launchctl kickstart -k "gui/$(id -u)/com.apple.iconservices.iconservicesagent" || true
  sudo -n launchctl kickstart -k system/com.apple.iconservices.iconservicesd || true
  if icon 240; then result="answered after restarting its agents"; else result="did not answer"; fi
fi
echo "::notice title=$label::IconServices $result after $(( $(date +%s) - start )) s"
