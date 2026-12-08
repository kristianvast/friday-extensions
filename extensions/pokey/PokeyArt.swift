import AppKit
import CoreGraphics

enum PokeyArt {
    static func color(from hex: String) -> NSColor {
        let cleaned = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else {
            return NSColor(calibratedRed: 0.97, green: 0.78, blue: 0.64, alpha: 1)
        }
        return NSColor(
            calibratedRed: CGFloat((value >> 16) & 0xFF) / 255.0,
            green: CGFloat((value >> 8) & 0xFF) / 255.0,
            blue: CGFloat(value & 0xFF) / 255.0,
            alpha: 1
        )
    }

    static func drawPointer(
        in ctx: CGContext, style: PointerStyle, colorHex: String, at tip: CGPoint,
        size: CGFloat, tilt: CGFloat, swing: CGFloat, scale: CGFloat, presentationMode: Bool
    ) {
        let fill = color(from: colorHex)
        let shade = fill.blended(withFraction: 0.24, of: .black) ?? fill
        let stroke = NSColor(calibratedWhite: 0.09, alpha: 0.94)

        ctx.saveGState()
        ctx.translateBy(x: tip.x, y: tip.y)
        ctx.rotate(by: tilt * 0.55 - swing * 1.15)
        ctx.scaleBy(x: size * scale, y: size * scale)
        ctx.translateBy(x: 0, y: -swing * 18)
        ctx.setShadow(offset: CGSize(width: 2, height: -4), blur: 7, color: NSColor.black.withAlphaComponent(0.32).cgColor)

        switch style {
        case .hand: drawTinyHand(in: ctx, fill: fill, shade: shade, stroke: stroke)
        case .paw: drawCatPaw(in: ctx, fill: fill, shade: shade, stroke: stroke)
        case .middle: drawMiddleHand(in: ctx, fill: fill, shade: shade, stroke: stroke)
        case .arrow: drawClassicArrow(in: ctx, fill: fill, stroke: stroke)
        case .friday: drawFridayPointer(in: ctx, stroke: stroke, squinting: scale < 0.94)
        }

        if presentationMode {
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setStrokeColor(NSColor(calibratedRed: 0.20, green: 0.83, blue: 0.60, alpha: 0.9).cgColor)
            ctx.setLineWidth(2.2)
            ctx.strokeEllipse(in: CGRect(x: -9, y: -9, width: 18, height: 18))
        }
        ctx.restoreGState()
    }

    static func drawFlash(in ctx: CGContext, flash: TapFlash, now: Double, accentHex: String) {
        let progress = min(1, max(0, (now - flash.startedAt) / flash.duration))
        guard progress < 1 else { return }
        let alpha = CGFloat(1 - progress)
        let rank = flash.level.rank
        let radius = CGFloat(14 + Double(rank) * 10) * CGFloat(0.35 + progress * 0.95)
        let accent = rank >= 3 ? NSColor(calibratedRed: 1.0, green: 0.42, blue: 0.24, alpha: alpha)
            : (rank >= 2 ? NSColor(calibratedRed: 0.98, green: 0.78, blue: 0.18, alpha: alpha) : color(from: accentHex).withAlphaComponent(alpha))

        ctx.saveGState()
        ctx.translateBy(x: flash.x, y: flash.y)
        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(CGFloat(2.0 + Double(rank) * 0.55) * alpha)
        ctx.strokeEllipse(in: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))

        let rays = [0, 4, 6, 8, 10][rank]
        if rays > 0 {
            let inner = radius * 0.68
            let outer = radius * (1.25 + CGFloat(rank) * 0.1)
            let rot = CGFloat(flash.seed) * 0.43
            ctx.setLineCap(.round)
            for i in 0..<rays {
                let angle = rot + CGFloat(i) * (.pi * 2 / CGFloat(rays))
                ctx.move(to: CGPoint(x: cos(angle) * inner, y: sin(angle) * inner))
                ctx.addLine(to: CGPoint(x: cos(angle) * outer, y: sin(angle) * outer))
            }
            ctx.strokePath()
        }
        if rank >= 4 {
            let second = radius * 0.62
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(alpha * 0.85).cgColor)
            ctx.setLineWidth(2.2 * alpha)
            ctx.strokeEllipse(in: CGRect(x: -second, y: -second, width: second * 2, height: second * 2))
        }
        ctx.restoreGState()
    }

    private static func drawCuff(in ctx: CGContext, rect: CGRect, stroke: NSColor) {
        let cuff = CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.setFillColor(NSColor(calibratedWhite: 0.96, alpha: 1).cgColor)
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(2.4)
        ctx.addPath(cuff)
        ctx.drawPath(using: .fillStroke)
    }

    private static func drawTinyHand(in ctx: CGContext, fill: NSColor, shade: NSColor, stroke: NSColor) {
        ctx.saveGState()
        ctx.rotate(by: 0.26)
        drawCuff(in: ctx, rect: CGRect(x: -17, y: -74, width: 34, height: 18), stroke: stroke)

        let hand = CGMutablePath()
        hand.move(to: CGPoint(x: 0, y: 0))
        hand.addCurve(to: CGPoint(x: 7, y: -12), control1: CGPoint(x: 5, y: 0), control2: CGPoint(x: 7, y: -5))
        hand.addLine(to: CGPoint(x: 7, y: -27))
        hand.addCurve(to: CGPoint(x: 15, y: -24), control1: CGPoint(x: 8, y: -23), control2: CGPoint(x: 14, y: -21))
        hand.addCurve(to: CGPoint(x: 16, y: -34), control1: CGPoint(x: 17, y: -27), control2: CGPoint(x: 17, y: -31))
        hand.addCurve(to: CGPoint(x: 23, y: -31), control1: CGPoint(x: 18, y: -30), control2: CGPoint(x: 22, y: -29))
        hand.addCurve(to: CGPoint(x: 22, y: -44), control1: CGPoint(x: 25, y: -35), control2: CGPoint(x: 24, y: -40))
        hand.addCurve(to: CGPoint(x: 14, y: -58), control1: CGPoint(x: 21, y: -51), control2: CGPoint(x: 18, y: -56))
        hand.addLine(to: CGPoint(x: -14, y: -58))
        hand.addCurve(to: CGPoint(x: -22, y: -37), control1: CGPoint(x: -20, y: -53), control2: CGPoint(x: -24, y: -44))
        hand.addCurve(to: CGPoint(x: -11, y: -26), control1: CGPoint(x: -21, y: -31), control2: CGPoint(x: -15, y: -27))
        hand.addLine(to: CGPoint(x: -7, y: -28))
        hand.addLine(to: CGPoint(x: -7, y: -12))
        hand.addCurve(to: CGPoint(x: 0, y: 0), control1: CGPoint(x: -7, y: -5), control2: CGPoint(x: -5, y: 0))
        hand.closeSubpath()

        ctx.setFillColor(fill.cgColor)
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(2.6)
        ctx.setLineJoin(.round)
        ctx.addPath(hand)
        ctx.drawPath(using: .fillStroke)

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(shade.cgColor)
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: 7, y: -28)); ctx.addLine(to: CGPoint(x: 7, y: -38))
        ctx.move(to: CGPoint(x: 15, y: -33)); ctx.addLine(to: CGPoint(x: 14, y: -42))
        ctx.move(to: CGPoint(x: -10, y: -32)); ctx.addQuadCurve(to: CGPoint(x: -4, y: -45), control: CGPoint(x: -5, y: -37))
        ctx.strokePath()
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.45).cgColor)
        ctx.fillEllipse(in: CGRect(x: -3.5, y: -9.5, width: 7, height: 6.5))
        ctx.restoreGState()
    }

    private static func drawCatPaw(in ctx: CGContext, fill: NSColor, shade: NSColor, stroke: NSColor) {
        ctx.saveGState()
        ctx.rotate(by: 0.22)
        ctx.setFillColor(fill.cgColor)
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(2.6)
        ctx.addPath(CGPath(roundedRect: CGRect(x: -21, y: -62, width: 42, height: 50), cornerWidth: 20, cornerHeight: 20, transform: nil))
        ctx.drawPath(using: .fillStroke)
        let toes = [
            CGRect(x: -20, y: -22, width: 13, height: 15), CGRect(x: -8, y: -15, width: 14, height: 16),
            CGRect(x: 6, y: -18, width: 13, height: 15), CGRect(x: 15, y: -28, width: 11, height: 13),
        ]
        for toe in toes { ctx.addEllipse(in: toe); ctx.drawPath(using: .fillStroke) }
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setFillColor(NSColor(calibratedRed: 0.96, green: 0.56, blue: 0.68, alpha: 1).cgColor)
        for toe in toes { ctx.fillEllipse(in: toe.insetBy(dx: 3.0, dy: 3.4)) }
        for pad in [CGRect(x: -11, y: -48, width: 13, height: 13), CGRect(x: -2, y: -48, width: 13, height: 13), CGRect(x: -8, y: -42, width: 16, height: 14)] {
            ctx.fillEllipse(in: pad)
        }
        ctx.setStrokeColor(shade.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(1.2)
        ctx.strokeEllipse(in: CGRect(x: -8, y: -42, width: 16, height: 14))
        ctx.restoreGState()
    }

    private static func drawMiddleHand(in ctx: CGContext, fill: NSColor, shade: NSColor, stroke: NSColor) {
        ctx.saveGState()
        ctx.rotate(by: 0.16)
        drawCuff(in: ctx, rect: CGRect(x: -16, y: -74, width: 32, height: 16), stroke: stroke)

        let silhouette = CGMutablePath()
        silhouette.move(to: CGPoint(x: 0, y: 0))
        silhouette.addCurve(to: CGPoint(x: 7, y: -10), control1: CGPoint(x: 5, y: 0), control2: CGPoint(x: 7, y: -4))
        silhouette.addLine(to: CGPoint(x: 7, y: -30))
        silhouette.addLine(to: CGPoint(x: 14, y: -30))
        silhouette.addCurve(to: CGPoint(x: 20, y: -44), control1: CGPoint(x: 20, y: -32), control2: CGPoint(x: 21, y: -38))
        silhouette.addCurve(to: CGPoint(x: 12, y: -60), control1: CGPoint(x: 19, y: -53), control2: CGPoint(x: 16, y: -60))
        silhouette.addLine(to: CGPoint(x: -12, y: -60))
        silhouette.addCurve(to: CGPoint(x: -20, y: -40), control1: CGPoint(x: -18, y: -58), control2: CGPoint(x: -21, y: -50))
        silhouette.addCurve(to: CGPoint(x: -14, y: -30), control1: CGPoint(x: -20, y: -34), control2: CGPoint(x: -17, y: -30))
        silhouette.addLine(to: CGPoint(x: -7, y: -30))
        silhouette.addLine(to: CGPoint(x: -7, y: -10))
        silhouette.addCurve(to: CGPoint(x: 0, y: 0), control1: CGPoint(x: -7, y: -4), control2: CGPoint(x: -5, y: 0))
        silhouette.closeSubpath()

        ctx.setFillColor(fill.cgColor)
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(2.6)
        ctx.setLineJoin(.round)
        ctx.addPath(silhouette)
        ctx.drawPath(using: .fillStroke)

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        for rect in [CGRect(x: -19, y: -39, width: 12, height: 14), CGRect(x: 7, y: -39, width: 11, height: 14), CGRect(x: 14, y: -45, width: 9, height: 13)] {
            ctx.setFillColor(fill.cgColor)
            ctx.setStrokeColor(stroke.cgColor)
            ctx.setLineWidth(2.0)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil))
            ctx.drawPath(using: .fillStroke)
        }
        ctx.setStrokeColor(shade.cgColor)
        ctx.setLineWidth(1.5)
        ctx.move(to: CGPoint(x: -12, y: -45)); ctx.addQuadCurve(to: CGPoint(x: 4, y: -43), control: CGPoint(x: -4, y: -38))
        ctx.strokePath()
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.45).cgColor)
        ctx.fillEllipse(in: CGRect(x: -3.5, y: -9.5, width: 7, height: 6.5))
        ctx.restoreGState()
    }

    private static func drawClassicArrow(in ctx: CGContext, fill: NSColor, stroke: NSColor) {
        let arrow = CGMutablePath()
        arrow.move(to: CGPoint(x: 0, y: 0))
        arrow.addLine(to: CGPoint(x: 0, y: -46))
        arrow.addLine(to: CGPoint(x: 11, y: -36))
        arrow.addLine(to: CGPoint(x: 18, y: -52))
        arrow.addLine(to: CGPoint(x: 26, y: -48))
        arrow.addLine(to: CGPoint(x: 19, y: -32))
        arrow.addLine(to: CGPoint(x: 33, y: -32))
        arrow.closeSubpath()

        ctx.setFillColor(fill.cgColor)
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(3.0)
        ctx.setLineJoin(.round)
        ctx.addPath(arrow)
        ctx.drawPath(using: .fillStroke)

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(2.0)
        ctx.move(to: CGPoint(x: 4, y: -9)); ctx.addLine(to: CGPoint(x: 4, y: -35))
        ctx.strokePath()
    }

    private static func drawFridayPointer(in ctx: CGContext, stroke: NSColor, squinting: Bool) {
        let mint = NSColor(calibratedRed: 0.20, green: 0.83, blue: 0.60, alpha: 1)
        let tipPath = CGMutablePath()
        tipPath.move(to: CGPoint(x: 0, y: 0))
        tipPath.addLine(to: CGPoint(x: 4, y: -21))
        tipPath.addLine(to: CGPoint(x: 20, y: -15))
        tipPath.closeSubpath()
        ctx.setFillColor(mint.cgColor)
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(2.2)
        ctx.setLineJoin(.round)
        ctx.addPath(tipPath)
        ctx.drawPath(using: .fillStroke)

        let head = CGPath(roundedRect: CGRect(x: 3, y: -46, width: 48, height: 34), cornerWidth: 16, cornerHeight: 16, transform: nil)
        ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.13, alpha: 0.96).cgColor)
        ctx.setStrokeColor(mint.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(2.2)
        ctx.addPath(head)
        ctx.drawPath(using: .fillStroke)

        ctx.setShadow(offset: .zero, blur: 6, color: mint.withAlphaComponent(0.75).cgColor)
        if squinting {
            ctx.setStrokeColor(mint.cgColor)
            ctx.setLineWidth(3.0)
            ctx.setLineCap(.round)
            for cx in [18.0, 36.0] {
                ctx.move(to: CGPoint(x: cx - 5, y: -31))
                ctx.addLine(to: CGPoint(x: cx, y: -26))
                ctx.addLine(to: CGPoint(x: cx + 5, y: -31))
            }
            ctx.strokePath()
        } else {
            ctx.setFillColor(mint.cgColor)
            ctx.fillEllipse(in: CGRect(x: 13, y: -35, width: 9, height: 12))
            ctx.fillEllipse(in: CGRect(x: 32, y: -35, width: 9, height: 12))
        }
    }
}
