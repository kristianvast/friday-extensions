import AppKit
import SwiftUI

public struct DancerStyle: Sendable {
    public let id: String
    public let label: String
    public let avatarName: String
    public let displayName: String
    public let neonNS: NSColor
    public let gloveNS: NSColor
    public let suitNS: NSColor
    public let whiteNS: NSColor
    public let showCrown: Bool
    public let showHeadphones: Bool

    public var neonColor: Color { Color(nsColor: neonNS) }
    public var gloveColor: Color { Color(nsColor: gloveNS) }

    public static let coach = DancerStyle(
        id: "coach",
        label: "COACH",
        avatarName: "michelle",
        displayName: "Coach",
        neonNS: NSColor(red: 0.0, green: 0.96, blue: 1.0, alpha: 1),
        gloveNS: NSColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 1),
        suitNS: NSColor(red: 0.10, green: 0.12, blue: 0.24, alpha: 1),
        whiteNS: NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1),
        showCrown: true,
        showHeadphones: false
    )

    public static let players: [DancerStyle] = [
        DancerStyle(
            id: "p1",
            label: "P1",
            avatarName: "michelle",
            displayName: "Michelle",
            neonNS: NSColor(red: 0.0, green: 0.92, blue: 1.0, alpha: 1),
            gloveNS: NSColor(red: 1.0, green: 0.16, blue: 0.58, alpha: 1),
            suitNS: NSColor(red: 0.08, green: 0.14, blue: 0.28, alpha: 1),
            whiteNS: NSColor(red: 0.96, green: 0.99, blue: 1.0, alpha: 1),
            showCrown: false,
            showHeadphones: true
        ),
        DancerStyle(
            id: "p2",
            label: "P2",
            avatarName: "amy",
            displayName: "Amy",
            neonNS: NSColor(red: 1.0, green: 0.18, blue: 0.62, alpha: 1),
            gloveNS: NSColor(red: 0.0, green: 0.96, blue: 1.0, alpha: 1),
            suitNS: NSColor(red: 0.24, green: 0.08, blue: 0.22, alpha: 1),
            whiteNS: NSColor(red: 1.0, green: 0.96, blue: 0.99, alpha: 1),
            showCrown: false,
            showHeadphones: false
        ),
        DancerStyle(
            id: "p3",
            label: "P3",
            avatarName: "mousey",
            displayName: "Mousey",
            neonNS: NSColor(red: 0.68, green: 1.0, blue: 0.05, alpha: 1),
            gloveNS: NSColor(red: 0.92, green: 0.25, blue: 1.0, alpha: 1),
            suitNS: NSColor(red: 0.10, green: 0.20, blue: 0.14, alpha: 1),
            whiteNS: NSColor(red: 0.97, green: 1.0, blue: 0.95, alpha: 1),
            showCrown: false,
            showHeadphones: true
        ),
        DancerStyle(
            id: "p4",
            label: "P4",
            avatarName: "doozy",
            displayName: "Doozy",
            neonNS: NSColor(red: 1.0, green: 0.74, blue: 0.05, alpha: 1),
            gloveNS: NSColor(red: 0.0, green: 0.92, blue: 1.0, alpha: 1),
            suitNS: NSColor(red: 0.24, green: 0.14, blue: 0.08, alpha: 1),
            whiteNS: NSColor(red: 1.0, green: 0.98, blue: 0.94, alpha: 1),
            showCrown: false,
            showHeadphones: false
        ),
    ]

    public static func player(_ index: Int) -> DancerStyle {
        players[max(0, min(players.count - 1, index))]
    }
}
