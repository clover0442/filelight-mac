// SPDX-FileCopyrightText: 2003-2004 Max Howell <max.howell@methylblue.com>
// SPDX-FileCopyrightText: 2008-2009 Martin Sandsmark <martin.sandsmark@kde.org>
// SPDX-FileCopyrightText: 2022 Harald Sitter <sitter@kde.org>
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
//
// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
//
// Port of upstream RadialMap::Map::colorise(), keeping Qt's integer HSV arithmetic so results
// can be compared with the original code.

/// A colour in Qt's integer HSV model: hue 0...359 (-1 for grey), saturation and value 0...255.
public struct HSV: Hashable, Sendable, CustomStringConvertible {
    public var hue: Int
    public var saturation: Int
    public var value: Int

    public init(hue: Int, saturation: Int, value: Int) {
        self.hue = hue
        self.saturation = saturation
        self.value = value
    }

    /// Components for SwiftUI's `Color(hue:saturation:brightness:)`.
    public var unitComponents: (hue: Double, saturation: Double, brightness: Double) {
        (hue < 0 ? 0 : Double(hue) / 360, Double(saturation) / 255, Double(value) / 255)
    }

    public var description: String { "\(hue),\(saturation),\(value)" }
}

/// An 8-bit RGB colour, the input of the accent scheme.
public struct RGB: Hashable, Sendable {
    public var red: Int
    public var green: Int
    public var blue: Int

    public init(red: Int, green: Int, blue: Int) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// `QColor::setRgb(r, g, b)` followed by `QColor::getHsv`, reproducing Qt 6's maths
    /// (`QColor::toHsv` in single precision, `qt_div_257` when narrowing to 8 bits).
    public var qtHSV: HSV {
        func div257(_ x: Int) -> Int { (x - (x >> 8) + 0x80) >> 8 }
        func qRound(_ x: Float) -> Int { Int(x + 0.5) }
        func fuzzyEqual(_ a: Float, _ b: Float) -> Bool { abs(a - b) * 100_000 <= min(abs(a), abs(b)) }

        let r = Float(red * 0x101) / 65535, g = Float(green * 0x101) / 65535, b = Float(blue * 0x101) / 65535
        let maximum = max(r, g, b), minimum = min(r, g, b)
        let delta = maximum - minimum
        let value = qRound(maximum * 65535)
        guard abs(delta) > 0.00001 else { return HSV(hue: -1, saturation: 0, value: div257(value)) }
        let saturation = qRound(delta / maximum * 65535)
        var hue: Float
        if fuzzyEqual(r, maximum) {
            hue = (g - b) / delta
        } else if fuzzyEqual(g, maximum) {
            hue = 2 + (b - r) / delta
        } else {
            hue = 4 + (r - g) / delta
        }
        hue *= 60
        if hue < 0 { hue += 360 }
        return HSV(hue: qRound(hue * 100) / 100, saturation: div257(saturation), value: div257(value))
    }
}

public struct SegmentColor: Hashable, Sendable {
    /// Fill (upstream `brush`).
    public var fill: HSV
    /// Outline (upstream `pen`). Upstream's QML map strokes with the text colour instead.
    public var outline: HSV
}

public enum ColorScheme: String, Hashable, Sendable, CaseIterable {
    /// Hue follows the angle. Upstream's default.
    case rainbow
    /// A gradient from the window background to the accent colour. Replaces upstream's "KDE"
    /// scheme, following its Windows variant which used the accent colour.
    case accent
    case highContrast
}

public struct ColorSettings: Hashable, Sendable {
    public var scheme: ColorScheme
    /// 0...100, upstream default 75.
    public var contrast: Int
    /// Accent scheme endpoints: angle 0 (and 360) uses `accentStart`, 180 degrees `accentEnd`.
    /// Upstream on Windows: start = accent colour, end = window background.
    public var accentStart: RGB
    public var accentEnd: RGB
    /// Rainbow in Dark Mode: values are scaled down so full-brightness colours do not glare
    /// next to a dark window. Upstream had no dark adjustment (1.0).
    public var rainbowValueScale: Double
    /// Rainbow in Dark Mode: files (drawn almost grey at the folder's value) are darkened further,
    /// because a near-white segment on a dark window outshines the coloured folders around it.
    /// Upstream had no dark adjustment (1.0).
    public var rainbowFileValueScale: Double

    public init(scheme: ColorScheme = .rainbow, contrast: Int = 75,
                accentStart: RGB = RGB(red: 0, green: 122, blue: 255),
                accentEnd: RGB = RGB(red: 236, green: 236, blue: 236),
                rainbowValueScale: Double = 1, rainbowFileValueScale: Double = 1) {
        self.scheme = scheme
        self.contrast = contrast
        self.accentStart = accentStart
        self.accentEnd = accentEnd
        self.rainbowValueScale = rainbowValueScale
        self.rainbowFileValueScale = rainbowFileValueScale
    }

    /// The value scale used for the Rainbow scheme in Dark Mode.
    public static let darkModeRainbowValueScale = 0.82
    /// The extra value scale for files in the Rainbow scheme in Dark Mode.
    public static let darkModeRainbowFileValueScale = 0.68

    /// Upstream's colours, adjusted for Dark Mode when `dark` is true.
    public static func standard(scheme: ColorScheme = .rainbow, contrast: Int = 75, dark: Bool) -> ColorSettings {
        ColorSettings(scheme: scheme, contrast: contrast,
                      rainbowValueScale: dark ? darkModeRainbowValueScale : 1,
                      rainbowFileValueScale: dark ? darkModeRainbowFileValueScale : 1)
    }
}

public enum SegmentColors {
    /// Colours for every segment of `map`, in the same shape as `map.rings`.
    public static func colors(for map: RadialMap, tree: FileTree, settings: ColorSettings) -> [[SegmentColor]] {
        let contrast = Double(settings.contrast) / 100
        var darkness = 1.0
        var result: [[SegmentColor]] = []
        result.reserveCapacity(map.rings.count)

        // KDE / accent gradient: per-component deltas across a half circle (2880).
        let c0 = settings.accentEnd, c1 = settings.accentStart
        let deltaRed = Double(c0.red - c1.red) / 2880
        let deltaGreen = Double(c0.green - c1.green) / 2880
        let deltaBlue = Double(c0.blue - c1.blue) / 2880

        for ring in map.rings {
            var colors: [SegmentColor] = []
            colors.reserveCapacity(ring.count)
            for segment in ring {
                var h = 0, s1 = 0, v1 = 0
                switch settings.scheme {
                case .highContrast:
                    colors.append(SegmentColor(fill: HSV(hue: 180, saturation: 0, value: Int(255.0 * contrast)),
                                               outline: HSV(hue: 0, saturation: 0, value: 0)))
                    continue
                case .accent:
                    var a = Int(segment.start)
                    if a > 2880 { a = 2880 - (a - 2880) }
                    let rgb = RGB(red: Int(deltaRed * Double(a)) + c1.red,
                                  green: Int(deltaGreen * Double(a)) + c1.green,
                                  blue: Int(deltaBlue * Double(a)) + c1.blue)
                    let hsv = rgb.qtHSV
                    h = hsv.hue
                    s1 = hsv.saturation
                    v1 = hsv.value
                case .rainbow:
                    h = Int(segment.start / 16)
                    s1 = 160
                    v1 = Int(255.0 / darkness * settings.rainbowValueScale)
                }

                let v2 = v1 - Int(contrast * Double(v1))
                let s2 = s1 + Int(contrast * Double(255 - s1))
                if s1 < 80 { s1 = 80 }

                let fill: HSV, outline: HSV
                if segment.isFilesGroup {
                    fill = HSV(hue: h, saturation: s2, value: v2 < 90 ? 90 : v2)
                    outline = HSV(hue: h, saturation: 17, value: v1)
                } else if !segment.isFolder {
                    let fileValue = settings.scheme == .rainbow ? Int(Double(v1) * settings.rainbowFileValueScale) : v1
                    fill = HSV(hue: h, saturation: 17, value: fileValue)
                    outline = HSV(hue: h, saturation: 17, value: v2)
                } else {
                    fill = HSV(hue: h, saturation: s1, value: v1)
                    outline = HSV(hue: h, saturation: s2, value: v2)
                }
                colors.append(SegmentColor(fill: fill, outline: outline))
            }
            result.append(colors)
            darkness += 0.04
        }
        return result
    }
}
