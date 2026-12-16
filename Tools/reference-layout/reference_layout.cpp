/***********************************************************************
 * SPDX-FileCopyrightText: 2003-2004 Max Howell <max.howell@methylblue.com>
 * SPDX-FileCopyrightText: 2008-2009 Martin Sandsmark <martin.sandsmark@kde.org>
 * SPDX-FileCopyrightText: 2022 Harald Sitter <sitter@kde.org>
 * SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
 *
 * SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
 ***********************************************************************/

// Reference implementation for the golden layout tests. It is upstream Filelight's
// RadialMap::Map::make / findVisibleDepth / setRingBreadth / build / colorise
// (src/radialMap/map.cpp at kde-upstream-base, bc88bb0) with the Qt types replaced by plain
// C++ so it builds without Qt. Changes from upstream are marked "PORT:":
//  - 64-bit size thresholds (upstream's `uint` overflows above ~1 TB; fixtures stay far below)
//  - children sorted by size, then name (upstream's std::sort leaves ties unordered)
//  - the "KDE" colour scheme takes its two endpoint colours from the command line
//
// Input (stdin): one entry per line
//   D <name>          enter a new folder
//   F <size> <name>   a file in the current folder
//   U                 leave the current folder
// Arguments: depth mapHeight margin showSmallFiles scheme(rainbow|accent|high) contrast
//            [r0 g0 b0 r1 g1 b1]   (accent: end colour, then start colour)
// Output: one line per segment, see printSegment().

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <iostream>
#include <memory>
#include <sstream>
#include <string>
#include <vector>

using FileSize = uint64_t;

#define MIN_RING_BREADTH 20
#define MAX_RING_BREADTH 60
#define MAX_DEGREE 5760
#define DEGREE_FACTOR 16
#ifndef M_PI
#define M_PI 3.14159265358979323846264338327
#endif
#define PI 3.141592653589793

struct Folder;

struct File {
    Folder *parent = nullptr;
    std::string name;
    FileSize size = 0;
    virtual ~File() = default;
    virtual bool isFolder() const { return false; }
    std::string path() const;
};

struct Folder : File {
    std::vector<std::shared_ptr<File>> files;
    unsigned children = 0;
    bool isFolder() const override { return true; }

    // Folder::append semantics
    void appendFile(const std::shared_ptr<File> &f) {
        children++;
        size += f->size;
        files.push_back(f);
    }
    void appendFolder(const std::shared_ptr<Folder> &d) {
        children += d->children;
        d->parent = this;
        appendFile(d);
    }
};

std::string File::path() const {
    std::string p = name;
    for (const Folder *d = parent; d && d->parent; d = d->parent) {
        p = d->name + "/" + p;
    }
    return p;
}

// ---- tiny QColor stand-in (Qt 6 semantics for the parts colorise() uses) ----
struct Color {
    int h = 0, s = 0, v = 0;
    void setHsv(int hh, int ss, int vv) { h = hh; s = ss; v = vv; }
    static int div257(int x) { return (x - (x >> 8) + 0x80) >> 8; }
    static int qRound(float x) { return int(x + 0.5f); }
    static bool fuzzyCompare(float a, float b) { return std::fabs(a - b) * 100000.f <= std::min(std::fabs(a), std::fabs(b)); }
    // setRgb + getHsv (QColor::toHsv)
    void setRgbAndConvert(int r8, int g8, int b8) {
        const float r = (r8 * 0x101) / 65535.f, g = (g8 * 0x101) / 65535.f, b = (b8 * 0x101) / 65535.f;
        const float mx = std::max({r, g, b}), mn = std::min({r, g, b});
        const float delta = mx - mn;
        const int value = qRound(mx * 65535);
        if (std::fabs(delta) <= 0.00001f) {
            h = -1; s = 0; v = div257(value);
            return;
        }
        const int saturation = qRound((delta / mx) * 65535);
        float hue;
        if (fuzzyCompare(r, mx)) hue = (g - b) / delta;
        else if (fuzzyCompare(g, mx)) hue = 2.0f + (b - r) / delta;
        else hue = 4.0f + (r - g) / delta;
        hue *= 60.0f;
        if (hue < 0.0f) hue += 360.0f;
        h = qRound(hue * 100.0f) / 100;
        s = div257(saturation);
        v = div257(value);
    }
};

struct Segment {
    std::shared_ptr<File> file;
    unsigned start, length;
    bool fake;
    bool hasHiddenChildren = false;
    int groupCount = 0;
    Color pen, brush;
    bool isFolder() const { return !fake && file->isFolder(); }
};

// ---- parameters (upstream Config) ----
static unsigned defaultRingDepth = 4;
static bool showSmallFiles = false;
static unsigned contrastSetting = 75;
static std::string scheme = "rainbow";
static int kdeColour[2][3] = {{236, 236, 236}, {0, 122, 255}};

// ---- RadialMap::Map state ----
static std::vector<std::vector<Segment>> m_signature;
static std::shared_ptr<Folder> m_root;
static FileSize m_minSize; // PORT: 64-bit
static std::vector<FileSize> m_limits;
static double m_height;
static unsigned MAP_2MARGIN;
static unsigned m_visibleDepth;
static int m_ringBreadth;

static void findVisibleDepth(const std::shared_ptr<Folder> &dir, unsigned currentDepth = 0)
{
    static unsigned stopDepth = 0;
    if (dir == m_root) {
        stopDepth = defaultRingDepth;
        m_visibleDepth = 0;
    }
    if (m_visibleDepth < currentDepth) {
        m_visibleDepth = currentDepth;
    }
    if (m_visibleDepth >= stopDepth) {
        return;
    }
    for (const auto &file : dir->files) {
        if (file->isFolder() && file->size > m_minSize) {
            findVisibleDepth(std::static_pointer_cast<Folder>(file), currentDepth + 1);
        }
    }
}

static void setRingBreadth()
{
    m_ringBreadth = (m_height - MAP_2MARGIN) / (2 * m_visibleDepth + 4);
    m_ringBreadth = std::clamp(m_ringBreadth, MIN_RING_BREADTH, MAX_RING_BREADTH);
}

static bool build(const std::shared_ptr<Folder> &dir, const unsigned depth = 0, unsigned a_start = 0, const unsigned a_end = MAX_DEGREE)
{
    if (dir->children == 0 || m_root->size == 0) {
        return false;
    }

    FileSize hiddenSize = 0;
    unsigned hiddenFileCount = 0;

    for (const auto &file : dir->files) {
        if (file->size < m_limits[depth] * 6) {
            hiddenSize += file->size;
            if (file->isFolder()) {
                hiddenFileCount += std::static_pointer_cast<Folder>(file)->children;
            }
            ++hiddenFileCount;
            continue;
        }

        auto a_len = (unsigned int)(MAX_DEGREE * ((double)file->size / (double)m_root->size));

        m_signature[depth].push_back(Segment{file, a_start, a_len, false});
        const size_t index = m_signature[depth].size() - 1;

        if (file->isFolder()) {
            bool hidden;
            if (depth != m_visibleDepth) {
                hidden = build(std::static_pointer_cast<Folder>(file), depth + 1, a_start, a_start + a_len);
            } else {
                hidden = true;
            }
            m_signature[depth][index].hasHiddenChildren = hidden;
        }

        a_start += a_len;
    }
    if (hiddenFileCount == dir->children && !showSmallFiles) {
        return true;
    }

    if ((depth == 0 || showSmallFiles) && hiddenSize >= m_limits[depth] && hiddenFileCount > 0) {
        auto group = std::make_shared<File>();
        group->size = hiddenSize;
        group->parent = dir.get();
        Segment s{group, a_start, a_end - a_start, true};
        s.groupCount = hiddenFileCount;
        m_signature[depth].push_back(s);
    }

    return false;
}

static void colorise()
{
    Color cp, cb;
    double darkness = 1;
    double contrast = (double)contrastSetting / (double)100;
    int h = 0, s1 = 0, s2 = 0, v1 = 0, v2 = 0;

    double deltaRed = (double)(kdeColour[0][0] - kdeColour[1][0]) / 2880;
    double deltaGreen = (double)(kdeColour[0][1] - kdeColour[1][1]) / 2880;
    double deltaBlue = (double)(kdeColour[0][2] - kdeColour[1][2]) / 2880;

    for (unsigned i = 0; i <= m_visibleDepth; ++i, darkness += 0.04) {
        for (auto &segment : m_signature[i]) {
            if (scheme == "accent") {
                int a = segment.start;
                if (a > 2880) {
                    a = 2880 - (a - 2880);
                }
                h = (int)(deltaRed * a) + kdeColour[1][0];
                s1 = (int)(deltaGreen * a) + kdeColour[1][1];
                v1 = (int)(deltaBlue * a) + kdeColour[1][2];
                cb.setRgbAndConvert(h, s1, v1);
                h = cb.h; s1 = cb.s; v1 = cb.v;
            } else if (scheme == "high") {
                cp.setHsv(0, 0, 0);
                cb.setHsv(180, 0, int(255.0 * contrast));
                segment.pen = cp;
                segment.brush = cb;
                continue;
            } else {
                h = int(segment.start / DEGREE_FACTOR);
                s1 = 160;
                v1 = (int)(255.0 / darkness);
            }

            v2 = v1 - int(contrast * v1);
            s2 = s1 + int(contrast * (255 - s1));

            if (s1 < 80) {
                s1 = 80;
            }

            if (segment.fake) {
                cb.setHsv(h, s2, (v2 < 90) ? 90 : v2);
                cp.setHsv(h, 17, v1);
            } else if (!segment.file->isFolder()) {
                cb.setHsv(h, 17, v1);
                cp.setHsv(h, 17, v2);
            } else {
                cb.setHsv(h, s1, v1);
                cp.setHsv(h, s2, v2);
            }
            segment.pen = cp;
            segment.brush = cb;
        }
    }
}

static void make(const std::shared_ptr<Folder> &tree)
{
    m_signature.clear();
    m_root = tree;
    m_minSize = (tree->size * 3) / (PI * m_height - MAP_2MARGIN);
    findVisibleDepth(tree);
    m_signature.resize(m_visibleDepth + 1);
    setRingBreadth();
    m_limits.resize(m_visibleDepth + 1);
    const double size = m_root->size;
    const double pi2B = M_PI * 4 * m_ringBreadth;
    for (unsigned depth = 0; depth <= m_visibleDepth; ++depth) {
        m_limits[depth] = FileSize(size / double(pi2B * (depth + 1))); // PORT: 64-bit
    }
    build(tree);
    colorise();
}

// ---- input / output ----

static void sortTree(const std::shared_ptr<Folder> &folder)
{
    // PORT: deterministic tie-break by name
    std::sort(folder->files.begin(), folder->files.end(), [](const auto &a, const auto &b) {
        if (a->size != b->size) return a->size > b->size;
        return a->name < b->name;
    });
    for (const auto &f : folder->files) {
        if (f->isFolder()) sortTree(std::static_pointer_cast<Folder>(f));
    }
}

static std::shared_ptr<Folder> readTree(std::istream &in)
{
    auto root = std::make_shared<Folder>();
    std::vector<std::shared_ptr<Folder>> stack{root};
    std::vector<std::shared_ptr<Folder>> completed;
    std::string line;
    while (std::getline(in, line)) {
        if (line.empty()) continue;
        if (line[0] == 'D') {
            auto d = std::make_shared<Folder>();
            d->name = line.substr(2);
            stack.push_back(d);
        } else if (line[0] == 'F') {
            std::istringstream fields(line.substr(2));
            FileSize size;
            fields >> size;
            std::string name;
            std::getline(fields, name);
            auto f = std::make_shared<File>();
            f->name = name.substr(1);
            f->size = size;
            f->parent = stack.back().get();
            stack.back()->appendFile(f);
        } else if (line[0] == 'U') {
            auto d = stack.back();
            stack.pop_back();
            stack.back()->appendFolder(d); // appended once complete, like LocalLister
        }
    }
    sortTree(root);
    return root;
}

static void printColor(const Color &c) { std::printf("%d,%d,%d", c.h, c.s, c.v); }

static void printSegment(unsigned ring, const Segment &s)
{
    std::printf("%u %u %u ", ring, s.start, s.length);
    if (s.fake) {
        std::printf("G %llu 0 [%s] %d ", (unsigned long long)s.file->size, s.file->parent->parent ? s.file->parent->path().c_str() : "", s.groupCount);
    } else {
        std::printf("%c %llu %d %s ", s.file->isFolder() ? 'D' : 'F', (unsigned long long)s.file->size, s.hasHiddenChildren ? 1 : 0, s.file->path().c_str());
    }
    printColor(s.brush);
    std::printf(" ");
    printColor(s.pen);
    std::printf("\n");
}

int main(int argc, char **argv)
{
    if (argc < 7) {
        std::fprintf(stderr, "usage: %s depth mapHeight margin showSmallFiles scheme contrast [r0 g0 b0 r1 g1 b1] < tree\n", argv[0]);
        return 2;
    }
    defaultRingDepth = std::atoi(argv[1]);
    m_height = std::atof(argv[2]);
    MAP_2MARGIN = std::atoi(argv[3]);
    showSmallFiles = std::atoi(argv[4]) != 0;
    scheme = argv[5];
    contrastSetting = std::atoi(argv[6]);
    if (argc >= 13) {
        for (int i = 0; i < 6; ++i) kdeColour[i / 3][i % 3] = std::atoi(argv[7 + i]);
    }

    auto tree = readTree(std::cin);
    make(tree);

    std::printf("visible %u breadth %d\n", m_visibleDepth, m_ringBreadth);
    for (unsigned ring = 0; ring < m_signature.size(); ++ring) {
        for (const auto &s : m_signature[ring]) {
            printSegment(ring, s);
        }
    }
    return 0;
}
