import Foundation

enum KeyZone: UInt8, CaseIterable {
    case alpha = 0
    case space = 1
    case enter = 2
    case backspace = 3
    case modifier = 4
    case numpad = 5
    case function = 6

    var name: String {
        switch self {
        case .alpha: return "alpha"
        case .space: return "space"
        case .enter: return "enter"
        case .backspace: return "backspace"
        case .modifier: return "modifier"
        case .numpad: return "numpad"
        case .function: return "function"
        }
    }
}

struct SwitchProfile {
    let slug: String
    let brand: String
    let name: String
    let description: String
    let colors: [String]
    let isNew: Bool
    let isTactile: Bool
    let aliases: [String]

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
    static let defaultSlug = "eg-oreo"

    static let builtIn: [SwitchProfile] = [
        SwitchProfile(
            slug: "eg-oreo",
            brand: "Everglide",
            name: "Oreo",
            description: "Deep tactile thock paired with a crisp, clean clack (real studio recording).",
            colors: ["#b2ada9", "#78716c"],
            isNew: false,
            isTactile: true,
            aliases: ["oreo", "everglide-oreo"]
        ),
        SwitchProfile(
            slug: "eg-crystal-purple",
            brand: "Everglide",
            name: "Crystal Purple",
            description: "Snappy tactile switch with bright top-end and pronounced upstroke (real studio recording).",
            colors: ["#f1acfb", "#e879f9"],
            isNew: false,
            isTactile: true,
            aliases: ["crystal-purple", "purple", "everglide-crystal-purple"]
        ),
        SwitchProfile(
            slug: "cherrymx-black-pbt",
            brand: "CherryMX",
            name: "Black PBT",
            description: "Classic heavy linear switch on thick PBT keycaps (real studio recording).",
            colors: ["#878078", "#44403c"],
            isNew: false,
            isTactile: false,
            aliases: ["japanese-black", "black", "cherrymx-black", "cherry-black"]
        ),
        SwitchProfile(
            slug: "cherrymx-red-abs",
            brand: "CherryMX",
            name: "Red ABS",
            description: "Smooth, light linear switch with crisp ABS keycap resonance (real studio recording).",
            colors: ["#fb7185", "#e11d48"],
            isNew: true,
            isTactile: false,
            aliases: ["super-red", "red", "cherrymx-red", "cherry-red"]
        ),
        SwitchProfile(
            slug: "cherrymx-brown-pbt",
            brand: "CherryMX",
            name: "Brown PBT",
            description: "Balanced tactile daily driver with warm PBT keycap body (real studio recording).",
            colors: ["#d6a374", "#8c5a32"],
            isNew: false,
            isTactile: true,
            aliases: ["brown", "cardboard", "cherrymx-brown", "cherry-brown"]
        ),
        SwitchProfile(
            slug: "cherrymx-blue-pbt",
            brand: "CherryMX",
            name: "Blue PBT",
            description: "Crisp click-jacket mechanical switch with unmistakable tactile snap (real studio recording).",
            colors: ["#7dd3fc", "#0284c7"],
            isNew: false,
            isTactile: true,
            aliases: ["blue", "clicky", "cherrymx-blue", "cherry-blue"]
        ),
        SwitchProfile(
            slug: "topre-purple-hybrid-pbt",
            brand: "Topre",
            name: "Purple Hybrid",
            description: "Silenced electro-capacitive thock on PBT keycaps — deep, creamy, and muted (real studio recording).",
            colors: ["#ddd6fe", "#7c3aed"],
            isNew: false,
            isTactile: true,
            aliases: ["topre", "milky-yellow", "cream", "topre-purple", "topre-hybrid"]
        )
    ]

    static func resolve(_ query: String) -> SwitchProfile? {
        let norm = normalize(query)
        return builtIn.first {
            $0.slug == norm
                || normalize($0.name) == norm
                || normalize($0.fullName) == norm
                || $0.aliases.contains(norm)
                || (norm.count >= 3 && (normalize($0.name).contains(norm) || normalize($0.fullName).contains(norm)))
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
