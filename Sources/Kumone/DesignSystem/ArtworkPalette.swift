import CoreGraphics
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Dominant-color extraction for artwork-driven backgrounds
/// (kaset's ColorExtractor approach: tiny bitmap, saturation-weighted averages).
///
/// Platform colors (sRGB), so native views use them directly; SwiftUI views
/// still read `primary`/`secondary` through `ArtworkPalette+SwiftUI.swift`.
struct ArtworkColors: Equatable {
    var primaryColor: PlatformColor
    var secondaryColor: PlatformColor

    static let fallback = ArtworkColors(
        primaryColor: .sRGB(red: 0.16, green: 0.16, blue: 0.20),
        secondaryColor: .sRGB(red: 0.09, green: 0.09, blue: 0.12)
    )
}

extension PlatformColor {
    static func sRGB(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) -> PlatformColor {
        #if os(macOS)
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
        #else
        UIColor(red: red, green: green, blue: blue, alpha: alpha)
        #endif
    }

    static func sRGB(hue: CGFloat, saturation: CGFloat, brightness: CGFloat, alpha: CGFloat = 1) -> PlatformColor {
        #if os(macOS)
        NSColor(colorSpace: .sRGB, hue: hue, saturation: saturation, brightness: brightness, alpha: alpha)
        #else
        UIColor(hue: hue, saturation: saturation, brightness: brightness, alpha: alpha)
        #endif
    }
}

enum ArtworkPalette {
    private static var cache: [String: ArtworkColors] = [:]

    @MainActor
    static func extract(from image: PlatformImage, cacheKey: String) -> ArtworkColors {
        if let cached = cache[cacheKey] {
            return cached
        }
        let colors = compute(from: image)
        if cache.count > 200 { cache.removeAll() }
        cache[cacheKey] = colors
        return colors
    }

    private typealias Sample = (h: CGFloat, s: CGFloat, b: CGFloat, weight: CGFloat)

    private static func samples(from image: PlatformImage, size: Int) -> [Sample] {
        guard let cgImage = image.cgImageRef else { return [] }
        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * size
        let bitsPerComponent = 8
        var rawData = [UInt8](repeating: 0, count: size * size * bytesPerPixel)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let context = CGContext(
            data: &rawData,
            width: size,
            height: size,
            bitsPerComponent: bitsPerComponent,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return [] }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var samples: [Sample] = []
        samples.reserveCapacity(size * size)
        for y in 0..<size {
            for x in 0..<size {
                let offset = (y * size + x) * bytesPerPixel
                let r = CGFloat(rawData[offset]) / 255.0
                let g = CGFloat(rawData[offset + 1]) / 255.0
                let b_val = CGFloat(rawData[offset + 2]) / 255.0
                let a = CGFloat(rawData[offset + 3]) / 255.0
                guard a > 0.1 else { continue }

                // Convert RGB to HSB
                let maxC = max(r, max(g, b_val))
                let minC = min(r, min(g, b_val))
                let delta = maxC - minC

                var h: CGFloat = 0
                let s: CGFloat = maxC == 0 ? 0 : delta / maxC
                let b: CGFloat = maxC

                if delta > 0.00001 {
                    if r == maxC {
                        h = (g - b_val) / delta
                    } else if g == maxC {
                        h = 2 + (b_val - r) / delta
                    } else {
                        h = 4 + (r - g) / delta
                    }
                    h /= 6.0
                    if h < 0 { h += 1.0 }
                }

                // Weight vivid mid-brightness pixels highest.
                let weight = s * (1 - abs(b - 0.55))
                samples.append((h, s, b, max(weight, 0.01)))
            }
        }
        return samples
    }

    #if os(macOS)
    /// Keep the two strongest distinct hues on an album cover. Averaging
    /// across the whole image can turn two vivid opposites into a third hue.
    @MainActor
    static func album(from image: NSImage) -> ArtworkColors? {
        let pixels = samples(from: image, size: 24)
        guard !pixels.isEmpty else { return nil }
        let count = 24
        var weights = [CGFloat](repeating: 0, count: count)
        let chromatic = pixels.filter { $0.s > 0.08 && $0.b > 0.10 }
        for pixel in chromatic {
            let bin = Int((pixel.h * CGFloat(count)).rounded()) % count
            // Smooth across bin boundaries, including red at the hue wrap.
            let score = pixel.weight * min(1, pixel.b * 2)
            weights[bin] += score
            weights[(bin + 1) % count] += score * 0.5
            weights[(bin + count - 1) % count] += score * 0.5
        }
        let strongest = weights.indices.max { weights[$0] < weights[$1] } ?? 0
        guard weights[strongest] > CGFloat(pixels.count) * 0.012 else {
            // Monochrome covers keep a neutral gradient.
            let brightness = pixels.reduce(CGFloat.zero) { $0 + $1.b } / CGFloat(pixels.count)
            let gray = NSColor.sRGB(hue: 0, saturation: 0, brightness: brightness)
            return ArtworkColors(primaryColor: gray, secondaryColor: gray)
        }

        func shade(around bin: Int) -> NSColor {
            let center = CGFloat(bin) / CGFloat(count)
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, total: CGFloat = 0
            for pixel in chromatic {
                let offset = pixel.h - center
                let distance = offset - offset.rounded()
                let weight = pixel.weight * max(0, 1 - abs(distance) * 10) * min(1, pixel.b * 2)
                hue += distance * weight
                saturation += pixel.s * weight
                brightness += pixel.b * weight
                total += weight
            }
            return .sRGB(hue: (1 + center + hue / total).truncatingRemainder(dividingBy: 1),
                         saturation: saturation / total, brightness: brightness / total)
        }
        let accents = weights.indices.filter {
            let distance = abs($0 - strongest)
            return min(distance, count - distance) >= 4 && weights[$0] >= weights[strongest] * 0.16
        }
        let primary = shade(around: strongest)
        let accent = accents.max { weights[$0] < weights[$1] }
        return ArtworkColors(primaryColor: primary, secondaryColor: accent.map(shade) ?? primary)
    }
    #endif

    private static func compute(from image: PlatformImage) -> ArtworkColors {
        let samples = samples(from: image, size: 10)
        guard !samples.isEmpty else { return .fallback }

        // Dominant hue = weighted circular mean.
        var sinSum: CGFloat = 0, cosSum: CGFloat = 0, weightSum: CGFloat = 0
        var satSum: CGFloat = 0, brightSum: CGFloat = 0
        for sample in samples {
            let angle = sample.h * 2 * .pi
            sinSum += sin(angle) * sample.weight
            cosSum += cos(angle) * sample.weight
            satSum += sample.s * sample.weight
            brightSum += sample.b * sample.weight
            weightSum += sample.weight
        }
        var hue = atan2(sinSum, cosSum) / (2 * .pi)
        if hue < 0 { hue += 1 }
        let saturation = min(satSum / weightSum * 1.15, 0.72)
        let brightness = brightSum / weightSum

        let primary = PlatformColor.sRGB(hue: hue, saturation: saturation,
                                         brightness: min(max(brightness, 0.32), 0.5))
        let secondary = PlatformColor.sRGB(hue: (hue + 0.06).truncatingRemainder(dividingBy: 1),
                                           saturation: min(saturation * 1.1, 0.8),
                                           brightness: min(max(brightness * 0.5, 0.12), 0.26))
        return ArtworkColors(primaryColor: primary, secondaryColor: secondary)
    }
}

extension ArtworkColors {
    /// Both colours as sRGB `CGColor`s, for Core Graphics drawing.
    var cgColors: (CGColor, CGColor) {
        (primaryColor.cgColor, secondaryColor.cgColor)
    }
}
