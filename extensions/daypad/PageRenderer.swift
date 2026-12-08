import AppKit
import CoreGraphics
import Foundation

enum PageRenderer {
    private static let grainCacheLock = NSLock()
    private nonisolated(unsafe) static var paperGrainCache: CGImage?
    private nonisolated(unsafe) static var clothGrainCache: CGImage?

    static func makeGrainImage(seed: Int, strength: Double, woven: Bool = false, size: Int = 128) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        var state = UInt64(bitPattern: Int64(seed))
        for y in 0..<size {
            for x in 0..<size {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                let u = Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992.0
                var delta = (u - 0.5) * 2.0
                if woven {
                    let thread = ((x % 3 == 0) ? 0.32 : 0.0) - ((y % 3 == 0) ? 0.28 : 0.0)
                    delta = max(-1.0, min(1.0, delta * 0.65 + thread))
                }
                let alpha = UInt8(min(255.0, max(0.0, abs(delta) * strength * 255.0)))
                let premul: UInt8 = delta >= 0 ? alpha : 0
                let base = (y * size + x) * 4
                bytes[base] = premul
                bytes[base + 1] = premul
                bytes[base + 2] = premul
                bytes[base + 3] = alpha
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)
        return provider.flatMap {
            CGImage(
                width: size,
                height: size,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: size * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: $0,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        }
    }

    static var paperGrain: CGImage? {
        grainCacheLock.withLock {
            if paperGrainCache == nil { paperGrainCache = makeGrainImage(seed: 7, strength: 0.045, woven: false) }
            return paperGrainCache
        }
    }

    static var clothGrain: CGImage? {
        grainCacheLock.withLock {
            if clothGrainCache == nil { clothGrainCache = makeGrainImage(seed: 21, strength: 0.09, woven: true) }
            return clothGrainCache
        }
    }

    private static func font(_ name: String, size: CGFloat, fallbackWeight: NSFont.Weight = .medium) -> NSFont {
        NSFont(name: name, size: size) ?? NSFont.systemFont(ofSize: size, weight: fallbackWeight)
    }

    private static func renderBitmap(size: CGSize, scale: CGFloat = 2.0, draw: (CGContext) -> Void) -> CGImage? {
        let w = Int(round(size.width * scale))
        let h = Int(round(size.height * scale))
        guard w > 0, h > 0,
              let ctx = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setShouldSmoothFonts(true)
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)

        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        draw(ctx)
        NSGraphicsContext.current = prev
        return ctx.makeImage()
    }

    static func renderBackTexture(dark: Bool, ripped: [Bool] = [false, false], scale: CGFloat = 2.0) -> CGImage? {
        let palette = DaypadPalette.resolve(dark: dark)
        let size = DaypadGeo.pageRect.size
        return renderBitmap(size: size, scale: scale) { ctx in
            let rect = CGRect(origin: .zero, size: size)
            drawPaperFill(in: ctx, rect: rect, palette: palette)
            ctx.setFillColor(NSColor.black.withAlphaComponent(dark ? 0.12 : 0.04).cgColor)
            ctx.fill(rect)
            punchHoles(in: ctx, rect: rect, ripped: ripped)
        }
    }

    static func renderCoverTexture(dark: Bool, language: String?, ripped: [Bool] = [false, false], scale: CGFloat = 2.0) -> CGImage? {
        let palette = DaypadPalette.resolve(dark: dark)
        let strings = DaypadStrings.forLanguage(language)
        let size = DaypadGeo.pageRect.size
        return renderBitmap(size: size, scale: scale) { ctx in
            let rect = CGRect(origin: .zero, size: size)
            drawPaperFill(in: ctx, rect: rect, palette: palette)

            let insetX: CGFloat = 22
            let contentW = rect.width - insetX * 2

            drawText(
                "DAYPAD",
                in: CGRect(x: insetX, y: 38, width: contentW, height: 18),
                font: font("Futura-Medium", size: 11.5),
                color: palette.accentRed,
                tracking: 2.2,
                alignment: .left
            )
            drawText(
                "FRIDAY",
                in: CGRect(x: insetX, y: 38, width: contentW, height: 18),
                font: font("Futura-Medium", size: 10.5),
                color: palette.fridayMint,
                tracking: 1.8,
                alignment: .right
            )

            drawDoubleRule(in: ctx, x: insetX, y: 58, width: contentW, color: palette.ink)

            drawText(
                strings.howItWorks,
                in: CGRect(x: insetX, y: 74, width: contentW, height: 30),
                font: font("BodoniSvtyTwoITCTT-Bold", size: 22, fallbackWeight: .bold),
                color: palette.ink,
                tracking: 0.2,
                alignment: .left
            )

            var y: CGFloat = 114
            for (gesture, action) in strings.gestures {
                drawText(
                    gesture,
                    in: CGRect(x: insetX, y: y, width: contentW, height: 16),
                    font: font("Futura-Medium", size: 11.5, fallbackWeight: .semibold),
                    color: palette.ink,
                    tracking: 0.3,
                    alignment: .left
                )
                drawText(
                    action,
                    in: CGRect(x: insetX, y: y + 14, width: contentW, height: 15),
                    font: font("Futura-Medium", size: 10.0),
                    color: palette.mutedInk,
                    tracking: 0.2,
                    alignment: .left
                )
                ctx.setFillColor(palette.rule.cgColor)
                ctx.fill(CGRect(x: insetX, y: y + 32, width: contentW, height: 0.5))
                y += 37
            }

            drawText(
                strings.coverPrompt,
                in: CGRect(x: insetX, y: rect.height - 38, width: contentW, height: 22),
                font: font("BradleyHandITCTT-Bold", size: 13.5),
                color: palette.penRed,
                tracking: 0.2,
                alignment: .center
            )

            punchHoles(in: ctx, rect: rect, ripped: ripped)
        }
    }

    static func renderPageTexture(
        date: Date,
        today: Date,
        agenda: DayAgenda?,
        dark: Bool,
        showAgenda: Bool,
        language: String?,
        ripped: [Bool] = [false, false],
        scale: CGFloat = 2.0
    ) -> CGImage? {
        let palette = DaypadPalette.resolve(dark: dark)
        let strings = DaypadStrings.forLanguage(language)
        let locale = (language?.isEmpty == false) ? Locale(identifier: language!) : Locale.current
        let info = DayInfo(date, calendar: .current, locale: locale)
        let isToday = Calendar.current.isDate(date, inSameDayAs: today)
        let size = DaypadGeo.pageRect.size

        let hasAgendaBlock = showAgenda && agenda != nil && !(agenda!.isEmpty)

        return renderBitmap(size: size, scale: scale) { ctx in
            let rect = CGRect(origin: .zero, size: size)
            drawPaperFill(in: ctx, rect: rect, palette: palette)

            let insetX: CGFloat = 20
            let contentW = rect.width - insetX * 2
            let headerColor = info.isSunday ? palette.accentRed : palette.ink

            drawText(
                info.monthName,
                in: CGRect(x: insetX, y: 36, width: contentW * 0.72, height: 18),
                font: font("Futura-Medium", size: 11.5),
                color: headerColor,
                tracking: 2.0,
                alignment: .left
            )
            drawText(
                info.yearString,
                in: CGRect(x: insetX + contentW * 0.65, y: 36, width: contentW * 0.35, height: 18),
                font: font("Futura-Medium", size: 11.5),
                color: palette.mutedInk,
                tracking: 1.5,
                alignment: .right
            )

            drawDoubleRule(in: ctx, x: insetX, y: 56, width: contentW, color: headerColor)

            drawText(
                info.weekdayName,
                in: CGRect(x: insetX, y: 66, width: contentW, height: 18),
                font: font("Futura-Medium", size: 11.5),
                color: headerColor,
                tracking: 2.6,
                alignment: .center
            )

            let numberFontSize: CGFloat = hasAgendaBlock ? 104 : 132
            let numberY: CGFloat = hasAgendaBlock ? 76 : 92
            let numberH: CGFloat = hasAgendaBlock ? 116 : 150
            drawText(
                "\(info.dayNumber)",
                in: CGRect(x: insetX - 6, y: numberY, width: contentW + 12, height: numberH),
                font: font("BodoniSvtyTwoITCTT-Bold", size: numberFontSize, fallbackWeight: .bold),
                color: headerColor,
                tracking: -2.0,
                alignment: .center
            )

            let midRuleY: CGFloat = hasAgendaBlock ? 196 : 254
            ctx.setFillColor(palette.rule.cgColor)
            ctx.fill(CGRect(x: insetX, y: midRuleY, width: contentW, height: 0.7))

            let metaY = midRuleY + 8
            drawMiniMonth(
                in: ctx,
                origin: CGPoint(x: insetX, y: metaY),
                info: info,
                isCurrentMonthToday: Calendar.current.isDate(date, equalTo: today, toGranularity: .month),
                todayDay: Calendar.current.component(.day, from: today),
                palette: palette
            )

            if isToday {
                drawTodayNote(
                    in: ctx,
                    center: CGPoint(x: rect.width * 0.58, y: metaY + 34),
                    label: strings.today,
                    palette: palette
                )
            } else if let note = agenda?.redPenNote, !note.isEmpty, !hasAgendaBlock {
                drawTodayNote(
                    in: ctx,
                    center: CGPoint(x: rect.width * 0.58, y: metaY + 34),
                    label: String(note.prefix(16)),
                    palette: palette
                )
            }

            drawMoonAndMeta(
                in: ctx,
                rightX: rect.width - insetX,
                topY: metaY,
                info: info,
                strings: strings,
                palette: palette
            )

            if hasAgendaBlock, let agenda {
                drawFridayAgendaStrip(
                    in: ctx,
                    rect: CGRect(x: insetX, y: 288, width: contentW, height: rect.height - 298),
                    agenda: agenda,
                    palette: palette
                )
            }

            punchHoles(in: ctx, rect: rect, ripped: ripped)
        }
    }

    static func renderCompositePreview(
        date: Date,
        today: Date,
        agenda: DayAgenda?,
        dark: Bool,
        showCover: Bool,
        showAgenda: Bool,
        language: String?,
        ripped: [Bool] = [false, false],
        scale: CGFloat = 2.0
    ) -> CGImage? {
        let palette = DaypadPalette.resolve(dark: dark)
        let canvas = CGSize(width: DaypadGeo.canvasWidth, height: DaypadGeo.canvasHeight)
        let pageImage: CGImage?
        if showCover {
            pageImage = renderCoverTexture(dark: dark, language: language, ripped: ripped, scale: scale)
        } else {
            pageImage = renderPageTexture(
                date: date,
                today: today,
                agenda: agenda,
                dark: dark,
                showAgenda: showAgenda,
                language: language,
                ripped: ripped,
                scale: scale
            )
        }

        return renderBitmap(size: canvas, scale: scale) { ctx in
            drawBoardAndStack(in: ctx, palette: palette)
            if let pageImage {
                ctx.saveGState()
                ctx.setShadow(
                    offset: CGSize(width: 0, height: 5),
                    blur: 10,
                    color: palette.boardShadow.withAlphaComponent(0.32).cgColor
                )
                ctx.translateBy(x: DaypadGeo.pageRect.minX, y: DaypadGeo.pageRect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(pageImage, in: CGRect(origin: .zero, size: DaypadGeo.pageRect.size))
                ctx.restoreGState()
            }
            drawBrassRings2D(in: ctx)
        }
    }

    static func writePNG(_ image: CGImage, to path: String) -> Bool {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func drawBoardAndStack(in ctx: CGContext, palette: DaypadPalette) {
        let board = DaypadGeo.boardRect
        let boardPath = CGPath(roundedRect: board, cornerWidth: 12, cornerHeight: 12, transform: nil)

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: 14),
            blur: 24,
            color: palette.boardShadow.withAlphaComponent(0.45).cgColor
        )
        ctx.addPath(boardPath)
        ctx.setFillColor(palette.boardBottom.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(boardPath)
        ctx.clip()
        if let grad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [palette.boardTop.cgColor, palette.boardBottom.cgColor] as CFArray,
            locations: [0, 1]
        ) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: board.minX, y: board.minY),
                end: CGPoint(x: board.maxX, y: board.maxY),
                options: []
            )
        }
        if let grain = clothGrain {
            ctx.draw(grain, in: CGRect(x: board.minX, y: board.minY, width: 128, height: 128), byTiling: true)
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(boardPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(palette.isDark ? 0.08 : 0.14).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        for layer in stride(from: 4, through: 1, by: -1) {
            let dy = CGFloat(layer) * 2.1
            let inset = CGFloat(layer) * 0.4
            let edgeRect = CGRect(
                x: DaypadGeo.pageRect.minX + inset,
                y: DaypadGeo.pageRect.minY + dy,
                width: DaypadGeo.pageRect.width - inset * 2,
                height: DaypadGeo.pageRect.height
            )
            ctx.setFillColor((layer % 2 == 0 ? palette.stackDark : palette.stackLight).cgColor)
            ctx.fill(edgeRect)
        }
    }

    static func drawBrassRings2D(in ctx: CGContext) {
        for hx in DaypadGeo.holeXs {
            let cx = DaypadGeo.pageRect.minX + hx
            let topY = DaypadGeo.boardRect.minY - 8
            let bottomY = DaypadGeo.pageRect.minY + DaypadGeo.holeYOffset + 3
            let ringRect = CGRect(x: cx - 5.2, y: topY, width: 10.4, height: bottomY - topY)
            let ringPath = CGPath(roundedRect: ringRect, cornerWidth: 5.2, cornerHeight: 5.2, transform: nil)

            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 1.5, height: 3), blur: 4, color: NSColor.black.withAlphaComponent(0.38).cgColor)
            ctx.addPath(ringPath)
            ctx.clip()
            if let grad = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [
                    NSColor(srgbRed: 0.56, green: 0.42, blue: 0.16, alpha: 1).cgColor,
                    NSColor(srgbRed: 0.98, green: 0.91, blue: 0.65, alpha: 1).cgColor,
                    NSColor(srgbRed: 0.80, green: 0.63, blue: 0.27, alpha: 1).cgColor,
                    NSColor(srgbRed: 0.44, green: 0.32, blue: 0.11, alpha: 1).cgColor,
                ] as CFArray,
                locations: [0.0, 0.35, 0.65, 1.0]
            ) {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: ringRect.minX, y: ringRect.midY),
                    end: CGPoint(x: ringRect.maxX, y: ringRect.midY),
                    options: []
                )
            }
            ctx.restoreGState()
        }
    }

    private static func drawPaperFill(in ctx: CGContext, rect: CGRect, palette: DaypadPalette) {
        if let grad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [palette.paperTop.cgColor, palette.paperBottom.cgColor] as CFArray,
            locations: [0, 1]
        ) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: rect.minX, y: rect.minY),
                end: CGPoint(x: rect.maxX, y: rect.maxY),
                options: []
            )
        }
        if let grain = paperGrain {
            ctx.saveGState()
            ctx.clip(to: rect)
            ctx.draw(grain, in: CGRect(x: 0, y: 0, width: 128, height: 128), byTiling: true)
            ctx.restoreGState()
        }
    }

    private static func drawDoubleRule(in ctx: CGContext, x: CGFloat, y: CGFloat, width: CGFloat, color: NSColor) {
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: x, y: y, width: width, height: 1.5))
        ctx.setFillColor(color.withAlphaComponent(0.7).cgColor)
        ctx.fill(CGRect(x: x, y: y + 3.0, width: width, height: 0.6))
    }

    private static func punchHoles(in ctx: CGContext, rect: CGRect, ripped: [Bool]) {
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        for (idx, hx) in DaypadGeo.holeXs.enumerated() {
            let cy = DaypadGeo.holeYOffset
            let r = DaypadGeo.holeRadius
            let isRipped = idx < ripped.count && ripped[idx]
            if isRipped {
                let tearPath = CGMutablePath()
                tearPath.move(to: CGPoint(x: hx - r * 1.65, y: 0))
                tearPath.addLine(to: CGPoint(x: hx - r * 1.1, y: cy * 0.45))
                tearPath.addLine(to: CGPoint(x: hx - r * 1.45, y: cy * 0.85))
                tearPath.addLine(to: CGPoint(x: hx - r * 0.9, y: cy + r * 1.15))
                tearPath.addLine(to: CGPoint(x: hx + r * 0.15, y: cy + r * 1.45))
                tearPath.addLine(to: CGPoint(x: hx + r * 1.25, y: cy + r * 0.85))
                tearPath.addLine(to: CGPoint(x: hx + r * 1.05, y: cy * 0.45))
                tearPath.addLine(to: CGPoint(x: hx + r * 1.7, y: 0))
                tearPath.closeSubpath()
                ctx.addPath(tearPath)
                ctx.fillPath()
            } else {
                let holeRect = CGRect(x: hx - r, y: cy - r, width: r * 2, height: r * 2)
                ctx.fillEllipse(in: holeRect)
            }
        }
        ctx.restoreGState()

        for (idx, hx) in DaypadGeo.holeXs.enumerated() {
            let isRipped = idx < ripped.count && ripped[idx]
            if !isRipped {
                let cy = DaypadGeo.holeYOffset
                let r = DaypadGeo.holeRadius
                ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.20).cgColor)
                ctx.setLineWidth(0.9)
                ctx.strokeEllipse(in: CGRect(x: hx - r, y: cy - r, width: r * 2, height: r * 2))
            }
        }
    }

    private static func drawMiniMonth(
        in ctx: CGContext,
        origin: CGPoint,
        info: DayInfo,
        isCurrentMonthToday: Bool,
        todayDay: Int,
        palette: DaypadPalette
    ) {
        let cellW: CGFloat = 15.0
        let cellH: CGFloat = 11.2
        let hdrFont = font("Futura-Medium", size: 6.8)
        let numFont = font("Futura-Medium", size: 7.4)

        for (col, sym) in info.weekdaySymbols.enumerated() {
            drawText(
                sym,
                in: CGRect(x: origin.x + CGFloat(col) * cellW, y: origin.y, width: cellW, height: cellH),
                font: hdrFont,
                color: palette.mutedInk,
                tracking: 0,
                alignment: .center
            )
        }

        for (rIdx, row) in info.monthRows.enumerated() {
            let y = origin.y + CGFloat(rIdx + 1) * cellH + 1
            for (cIdx, val) in row.enumerated() {
                guard let day = val else { continue }
                let cellRect = CGRect(x: origin.x + CGFloat(cIdx) * cellW, y: y, width: cellW, height: cellH)
                let isSelected = day == info.dayNumber
                let color: NSColor = isSelected ? palette.accentRed : palette.ink.withAlphaComponent(0.82)
                drawText(
                    "\(day)",
                    in: cellRect,
                    font: numFont,
                    color: color,
                    tracking: 0,
                    alignment: .center
                )
                if isSelected || (isCurrentMonthToday && day == todayDay) {
                    drawPenCircle(
                        in: ctx,
                        rect: cellRect.insetBy(dx: 0.6, dy: -0.8),
                        color: isSelected ? palette.penRed : palette.accentRed.withAlphaComponent(0.45)
                    )
                }
            }
        }
    }

    private static func drawPenCircle(in ctx: CGContext, rect: CGRect, color: NSColor) {
        let cx = rect.midX
        let cy = rect.midY
        let rx = rect.width * 0.52
        let ry = rect.height * 0.56
        let path = CGMutablePath()
        let steps = 44
        for i in 0...steps {
            let theta = (Double(i) / Double(steps)) * 7.033185307179586 - 2.4
            let wobble = 1.0 + 0.07 * sin(2.0 * theta + 0.6)
            let px = cx + CGFloat(cos(theta) * wobble) * rx
            let py = cy + CGFloat(sin(theta) * wobble) * ry
            if i == 0 { path.move(to: CGPoint(x: px, y: py)) }
            else { path.addLine(to: CGPoint(x: px, y: py)) }
        }
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(1.15)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawTodayNote(in ctx: CGContext, center: CGPoint, label: String, palette: DaypadPalette) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: -3.0 * .pi / 180.0)

        let textRect = CGRect(x: -44, y: -14, width: 88, height: 18)
        drawText(
            label,
            in: textRect,
            font: font("BradleyHandITCTT-Bold", size: 13.5),
            color: palette.penRed,
            tracking: 0.2,
            alignment: .center
        )

        let strokeRect = CGRect(x: -24, y: 2, width: 48, height: 6)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: strokeRect.minX, y: strokeRect.midY))
        path.addQuadCurve(
            to: CGPoint(x: strokeRect.maxX, y: strokeRect.minY + 1),
            control: CGPoint(x: strokeRect.midX, y: strokeRect.minY)
        )
        path.addQuadCurve(
            to: CGPoint(x: strokeRect.minX + strokeRect.width * 0.35, y: strokeRect.maxY),
            control: CGPoint(x: strokeRect.midX, y: strokeRect.midY)
        )
        ctx.addPath(path)
        ctx.setStrokeColor(palette.penRed.cgColor)
        ctx.setLineWidth(1.25)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawMoonAndMeta(
        in ctx: CGContext,
        rightX: CGFloat,
        topY: CGFloat,
        info: DayInfo,
        strings: DaypadStrings,
        palette: DaypadPalette
    ) {
        let moonSize: CGFloat = 15
        let moonRect = CGRect(x: rightX - moonSize, y: topY + 2, width: moonSize, height: moonSize)
        drawMoonGlyph(in: ctx, rect: moonRect, phase: info.moonPhase, palette: palette)

        let metaFont = font("Futura-Medium", size: 7.8)
        let metaW: CGFloat = 86
        drawText(
            info.moonName,
            in: CGRect(x: rightX - metaW, y: topY + 21, width: metaW, height: 12),
            font: metaFont,
            color: palette.mutedInk,
            tracking: 0.3,
            alignment: .right
        )
        drawText(
            "\(strings.dayOfYearPrefix) \(info.dayOfYear)/\(info.daysInYear)",
            in: CGRect(x: rightX - metaW, y: topY + 34, width: metaW, height: 12),
            font: metaFont,
            color: palette.mutedInk,
            tracking: 0.3,
            alignment: .right
        )
        drawText(
            "\(strings.weekPrefix) \(info.weekOfYear)",
            in: CGRect(x: rightX - metaW, y: topY + 47, width: metaW, height: 12),
            font: metaFont,
            color: palette.mutedInk,
            tracking: 0.3,
            alignment: .right
        )
    }

    private static func drawMoonGlyph(in ctx: CGContext, rect: CGRect, phase: Double, palette: DaypadPalette) {
        let r = min(rect.width, rect.height) * 0.5
        let cx = rect.midX
        let cy = rect.midY
        let k = cos(phase * 2.0 * .pi)
        let steps = 40
        let waxing = phase < 0.5

        let darkPath = CGMutablePath()
        for i in 0...steps {
            let a = (Double(i) * .pi) / Double(steps) - .pi / 2.0
            let x = cx + CGFloat((waxing ? -cos(a) : cos(a))) * r
            let y = cy + CGFloat(sin(a)) * r
            if i == 0 { darkPath.move(to: CGPoint(x: x, y: y)) }
            else { darkPath.addLine(to: CGPoint(x: x, y: y)) }
        }
        for i in stride(from: steps, through: 0, by: -1) {
            let a = (Double(i) * .pi) / Double(steps) - .pi / 2.0
            let x = cx + CGFloat(cos(a) * (waxing ? k : -k)) * r
            let y = cy + CGFloat(sin(a)) * r
            darkPath.addLine(to: CGPoint(x: x, y: y))
        }
        darkPath.closeSubpath()

        ctx.saveGState()
        ctx.addPath(darkPath)
        ctx.setFillColor(palette.ink.withAlphaComponent(0.75).cgColor)
        ctx.fillPath()
        ctx.setStrokeColor(palette.ink.withAlphaComponent(0.75).cgColor)
        ctx.setLineWidth(0.9)
        ctx.strokeEllipse(in: rect)
        ctx.restoreGState()
    }

    private static func drawFridayAgendaStrip(
        in ctx: CGContext,
        rect: CGRect,
        agenda: DayAgenda,
        palette: DaypadPalette
    ) {
        ctx.saveGState()
        ctx.setStrokeColor(palette.rule.cgColor)
        ctx.setLineWidth(0.7)
        ctx.setLineDash(phase: 0, lengths: [2, 2.5])
        ctx.move(to: CGPoint(x: rect.minX, y: rect.minY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        ctx.strokePath()
        ctx.restoreGState()

        var y = rect.minY + 6
        let maxY = rect.maxY - 2
        let rowH: CGFloat = 13.5
        let timeFont = font("Futura-Medium", size: 8.2)
        let titleFont = font("Futura-Medium", size: 8.5)
        let noteFont = font("BradleyHandITCTT-Bold", size: 10.0)

        for event in agenda.events.prefix(2) {
            guard y + rowH <= maxY else { break }
            ctx.setFillColor(palette.fridayMint.cgColor)
            ctx.fillEllipse(in: CGRect(x: rect.minX, y: y + 4.0, width: 4.5, height: 4.5))
            drawText(
                event.time,
                in: CGRect(x: rect.minX + 8, y: y, width: 36, height: rowH),
                font: timeFont,
                color: palette.fridayMint,
                tracking: 0.2,
                alignment: .left
            )
            drawText(
                truncate(event.title, max: 30),
                in: CGRect(x: rect.minX + 46, y: y, width: rect.width - 46, height: rowH),
                font: titleFont,
                color: palette.ink,
                tracking: 0.1,
                alignment: .left
            )
            y += rowH
        }

        for reminder in agenda.reminders.prefix(2) {
            guard y + rowH <= maxY else { break }
            ctx.setStrokeColor(palette.penRed.cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: CGRect(x: rect.minX, y: y + 3.8, width: 5.0, height: 5.0))
            drawText(
                reminder.time,
                in: CGRect(x: rect.minX + 8, y: y, width: 36, height: rowH),
                font: timeFont,
                color: palette.penRed,
                tracking: 0.2,
                alignment: .left
            )
            drawText(
                truncate(reminder.text, max: 30),
                in: CGRect(x: rect.minX + 46, y: y, width: rect.width - 46, height: rowH),
                font: titleFont,
                color: palette.ink,
                tracking: 0.1,
                alignment: .left
            )
            y += rowH
        }

        if let redNote = agenda.redPenNote, !redNote.isEmpty, y + rowH <= maxY {
            drawText(
                "✎ \(truncate(redNote, max: 38))",
                in: CGRect(x: rect.minX, y: y, width: rect.width, height: rowH + 1),
                font: noteFont,
                color: palette.penRed,
                tracking: 0.1,
                alignment: .left
            )
            y += rowH + 1
        }

        if let brief = agenda.morningBrief, !brief.isEmpty, y + rowH <= maxY {
            drawText(
                "Brief: \(truncate(brief, max: 40))",
                in: CGRect(x: rect.minX, y: y, width: rect.width, height: rowH),
                font: font("Futura-Medium", size: 7.8),
                color: palette.mutedInk,
                tracking: 0.1,
                alignment: .left
            )
            y += rowH
        }

        if let gem = agenda.savedGem, y + rowH <= maxY {
            drawText(
                "Saved [\(gem.collection)]: \(truncate(gem.title, max: 28))",
                in: CGRect(x: rect.minX, y: y, width: rect.width, height: rowH),
                font: font("Futura-Medium", size: 7.6),
                color: palette.fridayMint.withAlphaComponent(0.9),
                tracking: 0.1,
                alignment: .left
            )
        }
    }

    private static func truncate(_ text: String, max: Int) -> String {
        let singleLine = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if singleLine.count <= max { return singleLine }
        return String(singleLine.prefix(max - 1)) + "…"
    }

    private static func drawText(
        _ string: String,
        in rect: CGRect,
        font: NSFont,
        color: NSColor,
        tracking: CGFloat,
        alignment: NSTextAlignment
    ) {
        let para = NSMutableParagraphStyle()
        para.alignment = alignment
        para.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .kern: tracking,
            .paragraphStyle: para,
        ]
        NSAttributedString(string: string, attributes: attrs).draw(in: rect)
    }
}
