import AppKit
import CoreGraphics

extension PokeyArt {
    static func renderPreviewSheet(to url: URL) -> Bool {
        let width = 900
        let height = 240
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }

        ctx.setFillColor(NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.15, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let styles: [(PointerStyle, String, TapLevel)] = [
            (.hand, "#F7C6A3", .gentle),
            (.paw, "#F8FAFC", .medium),
            (.middle, "#E8B088", .strong),
            (.arrow, "#FACC15", .jab),
            (.friday, "#34D399", .mega),
        ]
        for (idx, item) in styles.enumerated() {
            let x = CGFloat(90 + idx * 180)
            let y = CGFloat(175)
            let flash = TapFlash(x: x, y: y, level: item.2, startedAt: 0, duration: 0.35, seed: idx + 1)
            drawFlash(in: ctx, flash: flash, now: 0.12, accentHex: item.1)
            drawPointer(in: ctx, style: item.0, colorHex: item.1, at: CGPoint(x: x, y: y), size: 1.5, tilt: -0.1, swing: 0.08, scale: 1.0, presentationMode: idx == 4)
        }

        guard let image = ctx.makeImage(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
        do {
            try png.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
