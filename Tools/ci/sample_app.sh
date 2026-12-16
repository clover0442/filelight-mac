#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
# SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
#
# Takes a `sample` of a process every few seconds while it runs, so a hang during the UI tests
# can be diagnosed afterwards with Tools/ci/main_thread_report.py. Runs until killed.
#
# Usage: Tools/ci/sample_app.sh <process name> <output folder>
process=$1
folder=$2
mkdir -p "$folder"
while true; do
  pid=$(pgrep -x "$process" | head -1)
  if [ -n "$pid" ]; then
    sudo -n sample "$pid" 2 -mayDie -file "$folder/sample-$(date +%H%M%S)-$pid.txt" > /dev/null 2>&1
  fi
  sleep 4
done
