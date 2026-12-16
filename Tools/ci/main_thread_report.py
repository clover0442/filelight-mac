#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
# SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
"""Summarises `sample` reports of the app's main thread as GitHub Actions notices, so a hang
in CI can be diagnosed from the checks API without downloading logs.

Usage: Tools/ci/main_thread_report.py "title" sample-1.txt sample-2.txt ...

For each report it finds the main thread's call graph and works out how many samples were spent
waiting for events (idle) and the heaviest path through the rest (busy). The busiest reports are
printed as ::notice annotations: the leaf functions that took the most samples, then the busy
path from the point where it leaves the run loop.
"""
import re
import sys

RUN_LOOP_WAIT = {"__CFRunLoopServiceMachPort", "_DPSNextEvent", "__CFRunLoopRun"}
LINE = re.compile(r"^(?P<prefix>[ +!:|]*)(?P<count>\d+) (?P<rest>.*)$")
LIMIT = 9  # notices per step; GitHub shows ten


class Frame:
    def __init__(self, depth, count, symbol):
        self.depth, self.count, self.symbol, self.children = depth, count, symbol, []

    @property
    def self_count(self):
        return self.count - sum(child.count for child in self.children)


def clean(rest):
    rest = re.sub(r"\s+\[0x[0-9a-f]+(,0x[0-9a-f]+)*\]\s*$", "", rest)
    rest = re.sub(r"\s+\+ \d+(\s|$)", " ", rest)
    rest = re.sub(r"\s{2,}", " ", rest).strip()
    return rest if len(rest) <= 150 else rest[:147] + "…"


def name(symbol):
    return symbol.split(" (in ")[0]


def main_thread(text):
    """The main thread's call tree from one `sample` report, or None."""
    if "Call graph:" not in text:
        return None
    graph = text.split("Call graph:", 1)[1]
    graph = re.split(r"\n\s*\n|\nTotal number in stack|\nSort by top of stack", graph, maxsplit=1)[0]
    root, stack = None, []
    for raw in graph.splitlines():
        m = LINE.match(raw)
        if not m:
            continue
        depth, count, rest = len(m["prefix"]), int(m["count"]), m["rest"]
        if rest.startswith("Thread_"):
            if root is not None:
                break  # the main thread comes first; stop at the next thread
            root = Frame(depth, count, rest.split("  ")[0] + " (main thread)")
            stack = [root]
            continue
        if root is None:
            continue
        frame = Frame(depth, count, clean(rest))
        while stack and stack[-1].depth >= depth:
            stack.pop()
        if not stack:
            break
        stack[-1].children.append(frame)
        stack.append(frame)
    return root


def idle_count(frame):
    """Samples spent waiting in the run loop for the next event. A mach_msg elsewhere is a
    synchronous call that blocks the thread, so it counts as busy."""
    if name(frame.symbol) == "__CFRunLoopServiceMachPort":
        return frame.count
    return sum(idle_count(child) for child in frame.children)


def busy_weight(frame):
    return frame.count - idle_count(frame)


def busy_path(root):
    """Heaviest path through the samples that were not waiting for events."""
    path, frame = [], root
    while frame.children:
        candidates = [c for c in frame.children if busy_weight(c) > 0]
        if not candidates:
            break
        frame = max(candidates, key=busy_weight)
        path.append(frame)
    return path


def leaves(frame, totals=None):
    """Busy samples by the function at the top of the stack."""
    totals = {} if totals is None else totals
    if name(frame.symbol) == "__CFRunLoopServiceMachPort":
        return totals
    if frame.self_count > 0:
        totals[name(frame.symbol)] = totals.get(name(frame.symbol), 0) + frame.self_count
    for child in frame.children:
        leaves(child, totals)
    return totals


def escape(text):
    return text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def prop(text):
    return escape(text).replace(":", "%3A").replace(",", "%2C")


def report(path):
    try:
        text = open(path, encoding="utf-8", errors="replace").read()
    except OSError as error:
        return None, f"{path}: {error}"
    root = main_thread(text)
    if root is None:
        return None, f"{path}: no main thread in the report"
    idle = idle_count(root)
    busy = root.count - idle
    lines = [f"{path.rsplit('/', 1)[-1]}: main thread {busy} of {root.count} samples busy"]
    lines.append("Top of stack: " + ", ".join(f"{n} {c}" for n, c in sorted(leaves(root).items(), key=lambda item: -item[1])[:8]))
    trail = busy_path(root)
    # Skip the start-up frames shared by every event loop; show from where the busy work begins.
    start = 0
    for index, frame in enumerate(trail):
        if name(frame.symbol) in RUN_LOOP_WAIT or "NSApplication run" in frame.symbol or "CFRunLoopRunSpecific" in frame.symbol:
            start = index
    # The blocking call is at the leaf end; keep the first frames for context and the last ones.
    shown = trail[start:]
    if len(shown) > 40:
        shown = shown[:6] + [None] + shown[-32:]
    lines += ["…" if f is None else f"{f.count} {f.symbol}" for f in shown]
    return busy, "\n".join(lines)[:3800]


def main():
    title = sys.argv[1] if len(sys.argv) > 1 else "Main thread"
    results = [report(p) for p in sys.argv[2:]]
    if not results:
        print(f"::notice title={prop(title)}::No samples were taken (the app was not running).")
        return
    busy = sorted((r for r in results if r[0] is not None), key=lambda r: -r[0])
    errors = [r[1] for r in results if r[0] is None]
    for _, message in busy[:LIMIT - 1]:
        print(f"::notice title={prop(title)}::{escape(message)}")
    if errors:
        print(f"::notice title={prop(title)}::{escape(chr(10).join(errors[:10]))}")


if __name__ == "__main__":
    main()
