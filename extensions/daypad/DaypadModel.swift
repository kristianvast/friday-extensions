import AppKit
import Foundation
import simd

enum DaypadGeo {
    static let canvasWidth: CGFloat = 376
    static let canvasHeight: CGFloat = 468

    static let boardRect = CGRect(x: 30, y: 20, width: 316, height: 418)
    static let pageRect = CGRect(x: 46, y: 30, width: 284, height: 384)

    static let cols: Int = 18
    static let rows: Int = 24
    static let vertCols: Int = cols + 1
    static let vertRows: Int = rows + 1
    static let vertCount: Int = vertCols * vertRows

    static let cw: Float = Float(pageRect.width) / Float(cols)
    static let ch: Float = Float(pageRect.height) / Float(rows)
    static let x0: Float = Float(pageRect.minX)
    static let topY: Float = -Float(pageRect.minY)
    static let boardTopY: Float = -Float(boardRect.minY)

    static let holeXs: [CGFloat] = [
        CGFloat(4) * pageRect.width / CGFloat(cols),
        CGFloat(14) * pageRect.width / CGFloat(cols),
    ]
    static let holeYOffset: CGFloat = 16
    static let holeRadius: CGFloat = 6.2
    static let pinColumns: [Int] = [4, 14]
    static let pinRow: Int = 1
    static let pinIndices: [Int] = pinColumns.map { pinRow * vertCols + $0 }

    static let camera = SIMD3<Float>(190, -70, 2200)

    static var ringRadius: Float {
        let holeY = topY - 16.0
        let ringTopY = boardTopY + 9.0
        let dy = ringTopY - holeY
        return (dy * dy + 21.16) / (2.0 * dy)
    }
    static let ringPipeRadius: Float = 3.4
    static let ringCenterY: Float = (boardTopY + 9.0) - ringRadius
}

enum DaypadAppearance: String, Codable, CaseIterable {
    case auto
    case light
    case dark

    static func parse(_ raw: String) -> DaypadAppearance? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "auto", "system", "match": return .auto
        case "light", "cream", "day": return .light
        case "dark", "charcoal", "night": return .dark
        default: return nil
        }
    }
}

enum DaypadSize: String, Codable, CaseIterable {
    case small
    case large

    var scale: CGFloat {
        switch self {
        case .small: return 0.78
        case .large: return 1.0
        }
    }

    static func parse(_ raw: String) -> DaypadSize? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "small", "sm", "compact", "laptop": return .small
        case "large", "lg", "big", "desktop", "normal": return .large
        default: return nil
        }
    }
}

struct DaypadPalette {
    let isDark: Bool
    let boardTop: NSColor
    let boardBottom: NSColor
    let boardShadow: NSColor
    let paperTop: NSColor
    let paperBottom: NSColor
    let ink: NSColor
    let mutedInk: NSColor
    let rule: NSColor
    let accentRed: NSColor
    let penRed: NSColor
    let stackLight: NSColor
    let stackDark: NSColor
    let fridayBadgeBg: NSColor
    let fridayMint: NSColor

    static func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    static func resolve(dark: Bool) -> DaypadPalette {
        if dark {
            return DaypadPalette(
                isDark: true,
                boardTop: color(0x252933),
                boardBottom: color(0x15181F),
                boardShadow: color(0x06070B),
                paperTop: color(0x363432),
                paperBottom: color(0x2B2927),
                ink: color(0xECE5D5),
                mutedInk: color(0xECE5D5, alpha: 0.68),
                rule: color(0xECE5D5, alpha: 0.24),
                accentRed: color(0xE65B4C),
                penRed: color(0xF2685A, alpha: 0.92),
                stackLight: color(0x403D3A),
                stackDark: color(0x242220),
                fridayBadgeBg: color(0x34D399, alpha: 0.14),
                fridayMint: color(0x5EEAD4)
            )
        }
        return DaypadPalette(
            isDark: false,
            boardTop: color(0x3A4358),
            boardBottom: color(0x262C3B),
            boardShadow: color(0x10131C),
            paperTop: color(0xF8F3E7),
            paperBottom: color(0xECE4D1),
            ink: color(0x2B2723),
            mutedInk: color(0x2B2723, alpha: 0.66),
            rule: color(0x2B2723, alpha: 0.22),
            accentRed: color(0xC8372D),
            penRed: color(0xCF2F27, alpha: 0.92),
            stackLight: color(0xE8DFCA),
            stackDark: color(0xD3C8AE),
            fridayBadgeBg: color(0x10B981, alpha: 0.11),
            fridayMint: color(0x0F766E)
        )
    }
}

struct DaypadStrings {
    let today: String
    let backToToday: String
    let turnAtMidnight: String
    let alwaysOnTop: String
    let sound: String
    let howItWorks: String
    let coverPrompt: String
    let gestures: [(String, String)]
    let dayOfYearPrefix: String
    let weekPrefix: String

    static func forLanguage(_ code: String?) -> DaypadStrings {
        let lang = (code?.isEmpty == false ? code! : Locale.preferredLanguages.first ?? "en")
            .lowercased()
            .split(separator: "-")
            .first
            .map(String.init) ?? "en"

        switch lang {
        case "nb", "no", "nn":
            return DaypadStrings(
                today: "I dag",
                backToToday: "Tilbake til i dag",
                turnAtMidnight: "Bla om ved midnatt",
                alwaysOnTop: "Alltid øverst",
                sound: "Papirlyder",
                howItWorks: "Slik fungerer det",
                coverPrompt: "Bla om eller riv av for å begynne",
                gestures: [
                    ("Dra opp", "Neste dag"),
                    ("Dra ned", "Forrige dag"),
                    ("Trekk til siden", "Riv av arket"),
                    ("Dobbeltklikk", "Tilbake til i dag"),
                    ("Sveip med to fingre", "Bla gjennom dager"),
                    ("Dra i platen", "Flytt kalenderen"),
                ],
                dayOfYearPrefix: "Dag",
                weekPrefix: "Uke"
            )
        case "de":
            return DaypadStrings(
                today: "Heute",
                backToToday: "Zurück zu heute",
                turnAtMidnight: "Um Mitternacht umblättern",
                alwaysOnTop: "Immer im Vordergrund",
                sound: "Papiergeräusche",
                howItWorks: "So funktioniert es",
                coverPrompt: "Blatt umschlagen oder abreißen, um zu beginnen",
                gestures: [
                    ("Nach oben ziehen", "Nächster Tag"),
                    ("Nach unten ziehen", "Vorheriger Tag"),
                    ("Zur Seite ziehen", "Blatt abreißen"),
                    ("Doppelklick", "Zurück zu heute"),
                    ("Mit zwei Fingern wischen", "Durch die Tage blättern"),
                    ("Rückwand ziehen", "Kalender verschieben"),
                ],
                dayOfYearPrefix: "Tag",
                weekPrefix: "KW"
            )
        case "fr":
            return DaypadStrings(
                today: "Aujourd'hui",
                backToToday: "Revenir à aujourd'hui",
                turnAtMidnight: "Tourner la page à minuit",
                alwaysOnTop: "Toujours au premier plan",
                sound: "Sons de papier",
                howItWorks: "Mode d'emploi",
                coverPrompt: "Tournez ou arrachez cette page pour commencer",
                gestures: [
                    ("Glisser vers le haut", "Jour suivant"),
                    ("Glisser vers le bas", "Jour précédent"),
                    ("Tirer sur le côté", "Arracher la page"),
                    ("Double-clic", "Revenir à aujourd'hui"),
                    ("Balayer à deux doigts", "Feuilleter les jours"),
                    ("Glisser le support", "Déplacer le calendrier"),
                ],
                dayOfYearPrefix: "Jour",
                weekPrefix: "Sem."
            )
        case "es":
            return DaypadStrings(
                today: "Hoy",
                backToToday: "Volver a hoy",
                turnAtMidnight: "Pasar la página a medianoche",
                alwaysOnTop: "Siempre visible",
                sound: "Sonidos de papel",
                howItWorks: "Cómo funciona",
                coverPrompt: "Pasa o arranca esta página para empezar",
                gestures: [
                    ("Arrastra hacia arriba", "Día siguiente"),
                    ("Arrastra hacia abajo", "Día anterior"),
                    ("Tira hacia un lado", "Arrancar la página"),
                    ("Doble clic", "Volver a hoy"),
                    ("Desliza con dos dedos", "Hojear los días"),
                    ("Arrastra la base", "Mover el calendario"),
                ],
                dayOfYearPrefix: "Día",
                weekPrefix: "Sem."
            )
        case "it":
            return DaypadStrings(
                today: "Oggi",
                backToToday: "Torna a oggi",
                turnAtMidnight: "Gira la pagina a mezzanotte",
                alwaysOnTop: "Sempre in primo piano",
                sound: "Suoni di carta",
                howItWorks: "Come funziona",
                coverPrompt: "Gira o strappa questa pagina per iniziare",
                gestures: [
                    ("Trascina in su", "Giorno successivo"),
                    ("Trascina in giù", "Giorno precedente"),
                    ("Tira di lato", "Strappa la pagina"),
                    ("Doppio clic", "Torna a oggi"),
                    ("Scorri con due dita", "Sfoglia i giorni"),
                    ("Trascina la base", "Sposta il calendario"),
                ],
                dayOfYearPrefix: "Giorno",
                weekPrefix: "Sett."
            )
        case "pt":
            return DaypadStrings(
                today: "Hoje",
                backToToday: "Voltar para hoje",
                turnAtMidnight: "Virar a página à meia-noite",
                alwaysOnTop: "Sempre no topo",
                sound: "Sons de papel",
                howItWorks: "Como funciona",
                coverPrompt: "Vire ou arranque esta página para começar",
                gestures: [
                    ("Arraste para cima", "Dia seguinte"),
                    ("Arraste para baixo", "Dia anterior"),
                    ("Puxe para o lado", "Arrancar a página"),
                    ("Duplo clique", "Voltar para hoje"),
                    ("Deslize com dois dedos", "Folhear os dias"),
                    ("Arraste a base", "Mover o calendário"),
                ],
                dayOfYearPrefix: "Dia",
                weekPrefix: "Sem."
            )
        case "nl":
            return DaypadStrings(
                today: "Vandaag",
                backToToday: "Terug naar vandaag",
                turnAtMidnight: "Blad omslaan om middernacht",
                alwaysOnTop: "Altijd bovenaan",
                sound: "Papiergeluiden",
                howItWorks: "Hoe het werkt",
                coverPrompt: "Sla om of scheur dit blad af om te beginnen",
                gestures: [
                    ("Omhoog slepen", "Volgende dag"),
                    ("Omlaag slepen", "Vorige dag"),
                    ("Opzij trekken", "Blad afscheuren"),
                    ("Dubbelklikken", "Terug naar vandaag"),
                    ("Met twee vingers vegen", "Door dagen bladeren"),
                    ("Bord slepen", "Kalender verplaatsen"),
                ],
                dayOfYearPrefix: "Dag",
                weekPrefix: "Week"
            )
        case "ja":
            return DaypadStrings(
                today: "今日",
                backToToday: "今日に戻る",
                turnAtMidnight: "深夜に自動でめくる",
                alwaysOnTop: "常に手前に表示",
                sound: "紙の音",
                howItWorks: "使い方",
                coverPrompt: "めくるか破って始めましょう",
                gestures: [
                    ("上にドラッグ", "次の日"),
                    ("下にドラッグ", "前の日"),
                    ("横に引く", "ページを破る"),
                    ("ダブルクリック", "今日に戻る"),
                    ("2本指スワイプ", "日をめくる"),
                    ("ボードをドラッグ", "位置を移動"),
                ],
                dayOfYearPrefix: "通算",
                weekPrefix: "第"
            )
        case "zh":
            return DaypadStrings(
                today: "今天",
                backToToday: "回到今天",
                turnAtMidnight: "午夜自动翻页",
                alwaysOnTop: "置顶显示",
                sound: "纸张音效",
                howItWorks: "使用说明",
                coverPrompt: "翻开或撕下此页以开始",
                gestures: [
                    ("向上拖动", "下一天"),
                    ("向下拖动", "上一天"),
                    ("向侧拉动", "撕下这一页"),
                    ("双击", "回到今天"),
                    ("双指滑动", "翻阅日期"),
                    ("拖动底板", "移动日历"),
                ],
                dayOfYearPrefix: "第",
                weekPrefix: "第"
            )
        default:
            return DaypadStrings(
                today: "Today",
                backToToday: "Back to Today",
                turnAtMidnight: "Turn the Page at Midnight",
                alwaysOnTop: "Always on Top",
                sound: "Paper Sounds",
                howItWorks: "How It Works",
                coverPrompt: "Turn or tear this page to begin",
                gestures: [
                    ("Drag up", "Next day"),
                    ("Drag down", "Previous day"),
                    ("Pull sideways", "Tear the page off"),
                    ("Double click", "Back to today"),
                    ("Two-finger swipe", "Flip through days"),
                    ("Drag the board", "Move the pad"),
                ],
                dayOfYearPrefix: "Day",
                weekPrefix: "Wk"
            )
        }
    }
}

struct DayInfo {
    let date: Date
    let dayKey: String
    let dayNumber: Int
    let weekdayName: String
    let monthName: String
    let yearString: String
    let isSunday: Bool
    let isWeekend: Bool
    let dayOfYear: Int
    let daysInYear: Int
    let weekOfYear: Int
    let moonPhase: Double
    let moonName: String
    let weekdaySymbols: [String]
    let monthRows: [[Int?]]

    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }

    static func parseDayKey(_ raw: String, calendar: Calendar = .current) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, parts[0] >= 1970, parts[0] <= 2199,
              (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        var comps = DateComponents()
        comps.year = parts[0]
        comps.month = parts[1]
        comps.day = parts[2]
        comps.hour = 12
        guard let date = calendar.date(from: comps) else { return nil }
        return dayKey(for: date, calendar: calendar) == trimmed ? date : nil
    }

    init(_ date: Date, calendar: Calendar = .current, locale: Locale = .current) {
        self.date = date
        self.dayKey = Self.dayKey(for: date, calendar: calendar)

        let comps = calendar.dateComponents([.year, .month, .day, .weekday, .weekOfYear], from: date)
        self.dayNumber = comps.day ?? 1
        let weekday = comps.weekday ?? 1
        self.isSunday = weekday == 1
        self.isWeekend = weekday == 1 || weekday == 7

        let fmt = DateFormatter()
        fmt.calendar = calendar
        fmt.locale = locale

        fmt.dateFormat = "EEEE"
        self.weekdayName = fmt.string(from: date).uppercased(with: locale)

        fmt.dateFormat = "MMMM"
        self.monthName = fmt.string(from: date).uppercased(with: locale)

        self.yearString = String(comps.year ?? 2026)
        self.dayOfYear = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        self.daysInYear = calendar.range(of: .day, in: .year, for: date)?.count ?? 365
        self.weekOfYear = comps.weekOfYear ?? 1

        let refEpoch: TimeInterval = 947_182_440.0
        let synodicMonth: TimeInterval = 29.53058867 * 86_400.0
        let elapsed = date.timeIntervalSince1970 - refEpoch
        var phase = (elapsed.truncatingRemainder(dividingBy: synodicMonth)) / synodicMonth
        if phase < 0 { phase += 1.0 }
        self.moonPhase = phase
        self.moonName = Self.phaseName(phase)

        let grid = Self.monthGrid(for: date, calendar: calendar, locale: locale)
        self.weekdaySymbols = grid.symbols
        self.monthRows = grid.rows
    }

    static func phaseName(_ phase: Double) -> String {
        switch phase {
        case ..<0.0625, 0.9375...: return "New Moon"
        case ..<0.1875: return "Waxing Crescent"
        case ..<0.3125: return "First Quarter"
        case ..<0.4375: return "Waxing Gibbous"
        case ..<0.5625: return "Full Moon"
        case ..<0.6875: return "Waning Gibbous"
        case ..<0.8125: return "Last Quarter"
        default: return "Waning Crescent"
        }
    }

    static func monthGrid(for date: Date, calendar: Calendar, locale: Locale) -> (symbols: [String], rows: [[Int?]]) {
        var cal = calendar
        cal.locale = locale
        let firstWeekday = cal.firstWeekday
        let rawSymbols = cal.veryShortStandaloneWeekdaySymbols
        var symbols: [String] = []
        for i in 0..<7 {
            let idx = (firstWeekday - 1 + i) % rawSymbols.count
            symbols.append(rawSymbols[idx].uppercased(with: locale))
        }

        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: date)) ?? date
        let daysCount = cal.range(of: .day, in: .month, for: monthStart)?.count ?? 30
        let startWeekday = cal.component(.weekday, from: monthStart)
        let leadingBlanks = (startWeekday - firstWeekday + 7) % 7

        var cells: [Int?] = Array(repeating: nil, count: leadingBlanks)
        cells.append(contentsOf: (1...daysCount).map { Optional($0) })
        while cells.count % 7 != 0 { cells.append(nil) }

        var rows: [[Int?]] = []
        for i in stride(from: 0, to: cells.count, by: 7) {
            rows.append(Array(cells[i..<min(i + 7, cells.count)]))
        }
        return (symbols, rows)
    }
}

struct DaypadConfig: Codable {
    var visible: Bool = true
    var shownDate: String? = nil
    var showCover: Bool = true
    var appearance: DaypadAppearance = .auto
    var size: DaypadSize = .large
    var alwaysOnTop: Bool = false
    var autoTurnMidnight: Bool = false
    var soundEnabled: Bool = true
    var showFridayAgenda: Bool = true
    var showSavedItem: Bool = true
    var language: String? = nil
    var windowOriginX: Double? = nil
    var windowOriginY: Double? = nil
    var notes: [String: String] = [:]
    var tornCount: Int = 0
    var lastAutoTurnDay: String? = nil

    static func fridayHome() -> URL {
        if let env = ProcessInfo.processInfo.environment["FRIDAY_HOME"], !env.isEmpty {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Friday", isDirectory: true)
    }

    static func configURL() -> URL {
        if let env = ProcessInfo.processInfo.environment["FRIDAY_DAYPAD_CONFIG"], !env.isEmpty {
            return URL(fileURLWithPath: env)
        }
        return fridayHome().appendingPathComponent("daypad.json")
    }

    static func load() -> DaypadConfig {
        let url = configURL()
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(DaypadConfig.self, from: data) else {
            return DaypadConfig()
        }
        return decoded
    }

    func save() {
        let url = Self.configURL()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func isDarkResolved() -> Bool {
        switch appearance {
        case .light: return false
        case .dark: return true
        case .auto:
            let style = UserDefaults.standard.string(forKey: "AppleInterfaceStyle")
            return style?.lowercased() == "dark"
        }
    }

    func toJSON() -> [String: Any] {
        var out: [String: Any] = [
            "visible": visible,
            "show_cover": showCover,
            "appearance": appearance.rawValue,
            "resolved_dark": isDarkResolved(),
            "size": size.rawValue,
            "always_on_top": alwaysOnTop,
            "auto_turn_midnight": autoTurnMidnight,
            "sound": soundEnabled,
            "show_agenda": showFridayAgenda,
            "show_saved": showSavedItem,
            "torn_count": tornCount,
            "notes_count": notes.count,
        ]
        if let shownDate { out["shown_date"] = shownDate }
        if let language { out["language"] = language }
        return out
    }
}
