#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
# SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
"""Copies build or test output from stdin to stdout and turns compiler errors and test failures
into GitHub Actions annotations, so they are visible from the checks API without the log.

Usage: some-command 2>&1 | Tools/ci/annotate.py "step name"
Exit status: always 0; check the command's own status with `set -o pipefail`.
"""
import os
import re
import sys

step = sys.argv[1] if len(sys.argv) > 1 else "build"
workspace = os.environ.get("GITHUB_WORKSPACE", os.getcwd()).rstrip("/") + "/"

compiler = re.compile(r"^(?P<file>/[^:]+):(?P<line>\d+):(?:(?P<col>\d+):)? (?P<kind>error|warning): (?P<msg>.*)$")
swift_testing = re.compile(r"recorded an issue at (?P<file>[^:]+):(?P<line>\d+):(?P<col>\d+): (?P<msg>.*)$")
xctest = re.compile(r"^(?P<file>/[^:]+):(?P<line>\d+): error: (?P<msg>.*)$")
summary = re.compile(r"(Test run with .*|Executed \d+ tests?.*|\*\* (BUILD|TEST) (SUCCEEDED|FAILED) \*\*|error: .*|Fatal error.*|Crash.*)")


def escape(text):
    return text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def prop(text):
    return escape(text).replace(":", "%3A").replace(",", "%2C")


seen = set()
counts = {"error": 0, "warning": 0, "notice": 0}
LIMIT = 10


def emit(kind, message, file=None, line=None, col=None):
    if counts[kind] >= LIMIT:
        return
    key = (kind, file, line, message)
    if key in seen:
        return
    seen.add(key)
    counts[kind] += 1
    props = [f"title={prop(step)}"]
    if file:
        rel = file[len(workspace):] if file.startswith(workspace) else file
        props.append(f"file={prop(rel)}")
        if line:
            props.append(f"line={line}")
        if col:
            props.append(f"col={col}")
    print(f"::{kind} {','.join(props)}::{escape(message[:900])}", flush=True)


tail = []
for raw in sys.stdin:
    line = raw.rstrip("\n")
    print(line, flush=True)
    plain = re.sub(r"\x1b\[[0-9;]*m", "", line)
    if m := compiler.match(plain):
        if m["kind"] == "error" or "deprecated" not in m["msg"]:
            emit(m["kind"], m["msg"], m["file"], m["line"], m["col"])
    elif m := swift_testing.search(plain):
        emit("error", f'{os.path.basename(m["file"])}:{m["line"]}: {m["msg"]}',
             m["file"] if m["file"].startswith("/") else None, m["line"], m["col"])
    elif m := xctest.match(plain):
        emit("error", m["msg"], m["file"], m["line"])
    if summary.search(plain):
        tail.append(plain.strip())

if tail:
    emit("notice", " | ".join(tail[-6:]))
