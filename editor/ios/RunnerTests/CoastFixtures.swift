// Swift 5 · CoastFixtures.swift · iOS 17 simulator · original generated lossless test inputs
import UIKit
import XCTest

@MainActor
enum CoastFixtures {
    private nonisolated static func ink(_ rgb: Int, _ opacity: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: opacity)
    }

    // Distinct layered scenes exercise gradients, color profiles and hard edges
    // without requiring access to Photos or a network asset.
    static func png(_ index: Int) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.preferredRange = .standard
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 960, height: 720)
        let data = UIGraphicsImageRenderer(size: size, format: format).pngData { frame in
            let ctx = frame.cgContext
            let palette = [
                [0x2E638A, 0x97C8C5, 0xFFBD80, 0x568DA0, 0x286079, 0x123A4C, 0x052732],
                [0x4D5495, 0xD89099, 0xFFD39B, 0xAD6285, 0x773F72, 0x412D58, 0x231B38],
                [0x164C65, 0x62B9B8, 0xFFF4CB, 0x66A39B, 0x387677, 0x16485B, 0x082D42]
            ][index]
            func gradient(_ ids: [Int], top: CGFloat, bottom: CGFloat) {
                let colors = ids.map { ink(palette[$0]) }
                if let blend = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                          colors: colors as CFArray, locations: nil) {
                    ctx.drawLinearGradient(blend, start: CGPoint(x: 0, y: top),
                                           end: CGPoint(x: 0, y: bottom), options: [])
                }
            }
            let sun = [CGFloat(614), 318, 520][index]
            let elevation = [CGFloat(240), 195, 248][index]
            gradient([0, 1, 2], top: 0, bottom: 421)
            ctx.setFillColor(ink(0xFFF4C8))
            ctx.fillEllipse(in: CGRect(x: sun - 89, y: elevation - 89, width: 178, height: 178))
            var value = UInt32(70 + index)
            func random() -> CGFloat {
                value = value &* 1664525 &+ 1013904223
                return CGFloat(value >> 16) / 65536
            }
            func ridge(_ coordinates: [CGFloat], tint: Int, baseline: CGFloat) {
                let path = CGMutablePath()
                path.move(to: CGPoint(x: 0, y: baseline))
                let steps = coordinates.count - 1
                for i in 0..<steps {
                    for j in 0..<24 {
                        let f = CGFloat(j) / 24
                        let x = (CGFloat(i) + f) * 960 / CGFloat(steps)
                        let y = coordinates[i] * (1 - f) + coordinates[i + 1] * f
                        path.addLine(to: CGPoint(x: x, y: y + random() * 8))
                    }
                }
                path.addLine(to: CGPoint(x: 960, y: coordinates[steps]))
                path.addLine(to: CGPoint(x: 960, y: baseline))
                path.closeSubpath()
                ctx.setFillColor(ink(palette[tint]))
                ctx.addPath(path)
                ctx.fillPath()
            }
            if index == 1 {
                ctx.translateBy(x: 960, y: 0)
                ctx.scaleBy(x: -1, y: 1)
            }
            let peak = 184 - CGFloat(index * 37)
            ridge([283, 248, 309, 214, 277, 229, 352, 373, 319, 258, 279], tint: 3, baseline: 421)
            ridge([228, 292, peak, 305, 331, 403, 422, 385, 360, 307, 273], tint: 4, baseline: 421)
            ridge([242, 297, 369, 395, 419, 420, 420, 410, 378, 348], tint: 5, baseline: 421)
            gradient([2, 1, 0, 5], top: 420, bottom: 720)
            let light = index == 1 ? 960 - sun : sun
            for _ in 0..<420 {
                let y = 421 + random() * 296
                let x = random() * 960
                let illuminated = abs(x - light) < 15 + (y - 418) * 0.39
                ctx.setFillColor(illuminated ? ink(0xFFF0AA, 0.7) : ink(palette[4], 0.24))
                ctx.fill(CGRect(x: x, y: y, width: 5 + random() * 58, height: 1 + random() * 2))
            }
            ridge([368, 411, 490, 509, 564, 580, 656, 750, 750, 763], tint: 5, baseline: 720)
            ridge([708, 742, 742, 723, 705, 653, 617, 520, 509, 426], tint: 6, baseline: 720)
            for i in 0..<44 {
                let x = CGFloat(i) * 6 + 700
                let y = 602 - (x - 700) * 0.58
                let height = (random() + 0.5) * (x - 640) * 0.48
                ctx.setFillColor(ink(palette[6]))
                for layer in 0...7 {
                    let top = y - height + CGFloat(layer) * height * 0.12
                    let radius = (CGFloat(layer) * 0.019 + 0.048) * height
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: x, y: top))
                    ctx.addLine(to: CGPoint(x: x + radius, y: top + height * 0.34))
                    ctx.addLine(to: CGPoint(x: x - radius, y: top + height * 0.34))
                    ctx.fillPath()
                }
            }
        }
        // Keep UIKit's color and pixel chunks, omit incidental authoring metadata.
        var output = Data(data.prefix(8))
        var start = 8
        while start < data.count {
            guard data.count - start >= 12 else { throw CocoaError(.fileReadCorruptFile) }
            let length = data[start..<(start + 4)].reduce(0) { $0 * 256 + Int($1) }
            let end = start + length + 12
            guard end <= data.count else { throw CocoaError(.fileReadCorruptFile) }
            let name = String(decoding: data[(start + 4)..<(start + 8)], as: UTF8.self)
            if !["eXIf", "tEXt", "zTXt", "iTXt", "tIME"].contains(name) {
                output.append(data[start..<end])
            }
            start = end
        }
        XCTAssertNotNil(UIImage(data: output))
        return output
    }
}
