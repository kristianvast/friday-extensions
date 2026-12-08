import Foundation

enum KeyZone: String, CaseIterable {
    case alpha
    case space
    case enter
    case backspace
    case modifier
    case numpad
    case function
}

struct SwitchAcousticSpec {
    let slug: String
    let brand: String
    let name: String
    let description: String
    let colors: [String]
    let isNew: Bool
    let isTactile: Bool

    let subHz: Double
    let subGain: Double
    let bodyHz: Double
    let bodyQ: Double
    let bodyGain: Double
    let presenceHz: Double
    let presenceQ: Double
    let presenceGain: Double
    let airHz: Double
    let airGain: Double

    let downDecayMs: Double
    let upDecayMs: Double
    let upCentroidRatio: Double
    let upGainRatio: Double
    let clickBurstMs: Double
    let transientSharpness: Double
    let spaceResonanceHz: Double
    let enterDecayScale: Double

    var fullName: String { "\(brand) \(name)" }

    func toJSON() -> [String: Any] {
        [
            "slug": slug,
            "brand": brand,
            "name": name,
            "full_name": fullName,
            "description": description,
            "colors": colors,
            "is_new": isNew,
            "tactile": isTactile,
            "custom": false
        ]
    }
}

enum SwitchCatalog {
    static let defaultSlug = "japanese-black"

    static let builtIn: [SwitchAcousticSpec] = [
        SwitchAcousticSpec(
            slug: "japanese-black",
            brand: "CherryMX",
            name: "Japanese Black",
            description: "Crisp, tight linear clack with bright top-end snap and fast decay.",
            colors: ["#878078", "#44403c"],
            isNew: false,
            isTactile: false,
            subHz: 175, subGain: 0.14,
            bodyHz: 1450, bodyQ: 2.2, bodyGain: 0.42,
            presenceHz: 3150, presenceQ: 2.8, presenceGain: 0.95,
            airHz: 8400, airGain: 0.58,
            downDecayMs: 14, upDecayMs: 11,
            upCentroidRatio: 0.62, upGainRatio: 0.58,
            clickBurstMs: 1.6, transientSharpness: 0.92,
            spaceResonanceHz: 310, enterDecayScale: 1.45
        ),
        SwitchAcousticSpec(
            slug: "crystal-purple",
            brand: "Everglide",
            name: "Crystal Purple",
            description: "Snappy tactile switch with sparkling highs and a crisp, pronounced upstroke.",
            colors: ["#f1acfb", "#e879f9"],
            isNew: false,
            isTactile: true,
            subHz: 155, subGain: 0.36,
            bodyHz: 1280, bodyQ: 2.0, bodyGain: 0.46,
            presenceHz: 3400, presenceQ: 2.6, presenceGain: 0.72,
            airHz: 7200, airGain: 0.76,
            downDecayMs: 22, upDecayMs: 17,
            upCentroidRatio: 0.70, upGainRatio: 0.92,
            clickBurstMs: 2.1, transientSharpness: 0.88,
            spaceResonanceHz: 290, enterDecayScale: 1.40
        ),
        SwitchAcousticSpec(
            slug: "oreo",
            brand: "Everglide",
            name: "Oreo",
            description: "Deep sub-thock bottom-out paired with a sharp tactile clack and resonant enter.",
            colors: ["#b2ada9", "#78716c"],
            isNew: false,
            isTactile: true,
            subHz: 148, subGain: 0.88,
            bodyHz: 1180, bodyQ: 2.4, bodyGain: 0.45,
            presenceHz: 2950, presenceQ: 3.1, presenceGain: 0.98,
            airHz: 5600, airGain: 0.34,
            downDecayMs: 26, upDecayMs: 14,
            upCentroidRatio: 1.32, upGainRatio: 0.86,
            clickBurstMs: 2.3, transientSharpness: 0.85,
            spaceResonanceHz: 235, enterDecayScale: 1.85
        ),
        SwitchAcousticSpec(
            slug: "cardboard",
            brand: "Flurples",
            name: "Cardboard",
            description: "Warm, poppy hollow thock with papery midrange bounce and deep spacebar.",
            colors: ["#f7baa1", "#f28c61"],
            isNew: false,
            isTactile: false,
            subHz: 195, subGain: 0.56,
            bodyHz: 420, bodyQ: 1.8, bodyGain: 0.68,
            presenceHz: 2650, presenceQ: 2.3, presenceGain: 0.84,
            airHz: 5100, airGain: 0.22,
            downDecayMs: 30, upDecayMs: 22,
            upCentroidRatio: 0.82, upGainRatio: 0.62,
            clickBurstMs: 2.6, transientSharpness: 0.72,
            spaceResonanceHz: 185, enterDecayScale: 1.35
        ),
        SwitchAcousticSpec(
            slug: "milky-yellow",
            brand: "Gateron",
            name: "Milky Yellow",
            description: "Creamy, warm, low-pitched linear favorite with muted highs and lively top-out.",
            colors: ["#fef6d7", "#fde481"],
            isNew: false,
            isTactile: false,
            subHz: 158, subGain: 0.82,
            bodyHz: 390, bodyQ: 1.9, bodyGain: 0.76,
            presenceHz: 1480, presenceQ: 2.0, presenceGain: 0.42,
            airHz: 3400, airGain: 0.14,
            downDecayMs: 24, upDecayMs: 18,
            upCentroidRatio: 1.48, upGainRatio: 1.05,
            clickBurstMs: 2.8, transientSharpness: 0.58,
            spaceResonanceHz: 240, enterDecayScale: 1.45
        ),
        SwitchAcousticSpec(
            slug: "super-red",
            brand: "Keychron",
            name: "Super Red",
            description: "Muted, deep, pillowy linear with soft low-mid body and minimal treble.",
            colors: ["#fb7185", "#e11d48"],
            isNew: true,
            isTactile: false,
            subHz: 145, subGain: 0.92,
            bodyHz: 710, bodyQ: 1.7, bodyGain: 0.74,
            presenceHz: 1350, presenceQ: 1.8, presenceGain: 0.36,
            airHz: 2800, airGain: 0.08,
            downDecayMs: 28, upDecayMs: 16,
            upCentroidRatio: 1.05, upGainRatio: 0.72,
            clickBurstMs: 3.1, transientSharpness: 0.48,
            spaceResonanceHz: 175, enterDecayScale: 1.50
        ),
        SwitchAcousticSpec(
            slug: "cream",
            brand: "NovelKeys",
            name: "Cream",
            description: "Signature marbly POM-on-POM mid-range clack with dry, focused woody snap.",
            colors: ["#fff3e6", "#fecf9a"],
            isNew: false,
            isTactile: false,
            subHz: 210, subGain: 0.16,
            bodyHz: 1580, bodyQ: 3.2, bodyGain: 0.88,
            presenceHz: 2850, presenceQ: 3.0, presenceGain: 0.94,
            airHz: 5200, airGain: 0.16,
            downDecayMs: 22, upDecayMs: 16,
            upCentroidRatio: 0.68, upGainRatio: 0.48,
            clickBurstMs: 1.9, transientSharpness: 0.84,
            spaceResonanceHz: 320, enterDecayScale: 1.38
        )
    ]

    static func resolve(_ query: String) -> SwitchAcousticSpec? {
        let norm = normalize(query)
        return builtIn.first {
            $0.slug == norm
                || normalize($0.name) == norm
                || normalize($0.fullName) == norm
                || normalize($0.name).contains(norm) && norm.count >= 3
        }
    }

    static func normalize(_ raw: String) -> String {
        raw.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: " ", with: "-")
    }
}

enum KeyboardLayout {
    static func classify(keyCode: Int64) -> KeyZone {
        switch keyCode {
        case 49: return .space
        case 36, 76: return .enter
        case 51, 117: return .backspace
        case 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 48, 53: return .modifier
        case 65, 67, 69, 71, 75, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92: return .numpad
        case 96, 97, 98, 99, 100, 101, 103, 105, 107, 109, 111, 113, 118, 120, 122: return .function
        default: return .alpha
        }
    }

    static func spatialPan(keyCode: Int64) -> Float {
        let col: Float
        switch keyCode {
        case 53, 50, 48, 57, 56, 59, 63, 18, 12, 0, 6: col = 0.08
        case 19, 13, 1, 7, 58: col = 0.18
        case 20, 14, 2, 8, 55: col = 0.28
        case 21, 15, 3, 9: col = 0.36
        case 23, 17, 5, 11: col = 0.44
        case 49, 22, 16, 4, 45: col = 0.50
        case 26, 32, 38, 46: col = 0.58
        case 28, 34, 40, 43, 54: col = 0.66
        case 25, 31, 37, 47, 61: col = 0.74
        case 29, 35, 41, 44, 62: col = 0.82
        case 27, 24, 33, 30, 42, 39, 36, 51, 60: col = 0.90
        case 123, 124, 125, 126, 65, 67, 69, 71, 75, 76, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92: col = 0.96
        default: col = 0.50
        }
        return (col * 2.0 - 1.0) * 0.65
    }
}
