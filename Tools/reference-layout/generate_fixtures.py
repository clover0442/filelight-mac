#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
# SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
"""Regenerates the golden layout fixtures from the upstream reference implementation.

Usage: Tools/reference-layout/generate_fixtures.py
Builds reference_layout.cpp with the system C++ compiler, writes seeded random trees and runs
every case in CASES through it. Output: Packages/FilelightCore/Tests/FilelightCoreTests/Fixtures/layout/
"""
import os
import random
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
OUT = os.path.join(ROOT, "Packages", "FilelightCore", "Tests", "FilelightCoreTests", "Fixtures", "layout")

# depth mapHeight margin showSmallFiles scheme contrast [accent colours]
CASES = [
    "4 240 40 0 rainbow 75",            # upstream QML defaults
    "2 240 40 1 rainbow 30",
    "6 600 40 0 high 75",
    "4 900 40 1 accent 75 236 236 236 0 122 255",
    "0 240 40 0 rainbow 100",
    "8 1400 40 1 rainbow 0",
]

NAMES = ["Library", "Caches", "node_modules", "Photos Library.photoslibrary", "Con 자백", "Musik", "src",
         "build", "Movies", "Documents", "très long nom", "a", "b", "c", "data", "logs", "Downloads"]


def random_tree(rng, depth, budget):
    """Returns lines describing a folder's content."""
    lines = []
    used = set()

    def unique(base):
        name = base
        n = 1
        while name in used:
            n += 1
            name = f"{base} {n}"
        used.add(name)
        return name

    file_count = rng.choice([0, 1, 2, 3, 5, 8, 20, 60])
    for _ in range(file_count):
        if budget[0] <= 0:
            break
        budget[0] -= 1
        kind = rng.random()
        if kind < 0.1:
            size = 0
        elif kind < 0.5:
            size = int(10 ** rng.uniform(2, 5))
        elif kind < 0.9:
            size = int(10 ** rng.uniform(5, 8))
        else:
            size = int(10 ** rng.uniform(8, 10.5))
        if rng.random() < 0.1:
            size = 4096  # ties
        lines.append(f"F {size} {unique('file' + str(rng.randrange(1000)) + rng.choice(['.txt', '.mov', '', '.dylib']))}")
    if depth > 0:
        for _ in range(rng.choice([0, 1, 2, 3, 4, 6])):
            if budget[0] <= 0:
                break
            budget[0] -= 1
            lines.append(f"D {unique(rng.choice(NAMES))}")
            lines.extend(random_tree(rng, depth - 1, budget))
            lines.append("U")
    return lines


def hand_written():
    return {
        # upstream autotests/mapUpdateTest.cpp
        "empty-root": [],
        "empty-child": ["D empty", "U"],
        "grouped-files": ["F 10000 large", "F 30 small-a", "F 30 small-b"],
        # one dominant folder with a long tail
        "long-tail": ["D big"] + [f"F {10**7} chunk{i}" for i in range(5)] + ["U"]
        + [f"F {i * 37 + 1} tiny{i}" for i in range(200)],
        "deep-chain": [line for i in range(12) for line in [f"D level{i}", f"F {2**(20 - i)} f{i}"]]
        + ["U"] * 12,
    }


def main():
    os.makedirs(OUT, exist_ok=True)
    for name in os.listdir(OUT):
        os.remove(os.path.join(OUT, name))

    with tempfile.TemporaryDirectory() as work:
        binary = os.path.join(work, "reference_layout")
        compiler = os.environ.get("CXX", "c++")
        subprocess.run([compiler, "-std=c++17", "-O1", "-o", binary, os.path.join(HERE, "reference_layout.cpp")], check=True)

        trees = hand_written()
        for seed in range(12):
            rng = random.Random(seed)
            trees[f"random-{seed:02d}"] = random_tree(rng, rng.choice([2, 3, 5, 7]), [rng.choice([40, 150, 600])])

        cases = []
        for tree_name, lines in sorted(trees.items()):
            with open(os.path.join(OUT, tree_name + ".tree"), "w", encoding="utf-8") as f:
                f.write("\n".join(lines) + ("\n" if lines else ""))
            for index, args in enumerate(CASES):
                result = subprocess.run([binary] + args.split(), input="\n".join(lines).encode(), capture_output=True, check=True)
                expected = f"{tree_name}.{index}.expected"
                with open(os.path.join(OUT, expected), "wb") as f:
                    f.write(result.stdout)
                cases.append(f"{tree_name}\t{index}\t{args}")
        with open(os.path.join(OUT, "cases.tsv"), "w", encoding="utf-8") as f:
            f.write("\n".join(cases) + "\n")
    print(f"wrote {len(cases)} cases to {os.path.relpath(OUT, ROOT)}")


if __name__ == "__main__":
    sys.exit(main())
