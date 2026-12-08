import Foundation

struct CalendarAgendaItem: Codable {
    let time: String
    let title: String
    let account: String
    let allDay: Bool

    func toJSON() -> [String: Any] {
        [
            "time": time,
            "title": title,
            "account": account,
            "all_day": allDay,
        ]
    }
}

struct ReminderAgendaItem: Codable {
    let id: String
    let time: String
    let text: String
    let repeatRule: String
    let isPrompt: Bool

    func toJSON() -> [String: Any] {
        [
            "id": id,
            "time": time,
            "text": text,
            "repeat": repeatRule,
            "prompt": isPrompt,
        ]
    }
}

struct SavedGemItem: Codable {
    let title: String
    let collection: String
    let source: String
    let snippet: String

    func toJSON() -> [String: Any] {
        [
            "title": title,
            "collection": collection,
            "source": source,
            "snippet": snippet,
        ]
    }
}

struct DayAgenda {
    let dayKey: String
    let events: [CalendarAgendaItem]
    let reminders: [ReminderAgendaItem]
    let morningBrief: String?
    let eveningWrap: String?
    let savedGem: SavedGemItem?
    let redPenNote: String?
    let calendarConnected: Bool

    var isEmpty: Bool {
        events.isEmpty && reminders.isEmpty && morningBrief == nil && savedGem == nil && (redPenNote?.isEmpty ?? true)
    }

    func toJSON() -> [String: Any] {
        var out: [String: Any] = [
            "date": dayKey,
            "calendar_connected": calendarConnected,
            "events": events.map { $0.toJSON() },
            "reminders": reminders.map { $0.toJSON() },
        ]
        if let morningBrief, !morningBrief.isEmpty { out["morning_brief"] = morningBrief }
        if let eveningWrap, !eveningWrap.isEmpty { out["evening_wrap"] = eveningWrap }
        if let savedGem { out["saved_item"] = savedGem.toJSON() }
        if let redPenNote, !redPenNote.isEmpty { out["note"] = redPenNote }
        return out
    }
}

final class FridayContextStore: @unchecked Sendable {
    static let shared = FridayContextStore()

    private struct ProactiveStore: Decodable {
        struct Reminder: Decodable {
            let id: String
            let text: String
            let at: Date
            let `repeat`: String?
            let everyMinutes: Int?
            let prompt: Bool?
        }
        struct Message: Decodable {
            let at: Date
            let kind: String
            let text: String
        }
        let reminders: [Reminder]?
        let history: [Message]?
    }

    private struct CachedEvents {
        let fetchedAt: Date
        let events: [CalendarAgendaItem]
    }

    private struct TokenCache {
        let token: String
        let expires: Date
    }

    private let lock = NSLock()
    private var eventCache: [String: CachedEvents] = [:]
    private var tokenCache: [String: TokenCache] = [:]
    private var inFlightDays: Set<String> = []

    var onAgendaUpdated: ((String) -> Void)?

    private var isOffline: Bool {
        ProcessInfo.processInfo.environment["FRIDAY_DAYPAD_OFFLINE"] == "1"
            || ProcessInfo.processInfo.environment["FRIDAY_DAYPAD_HEADLESS"] == "1"
    }

    func agenda(for date: Date, redPenNote: String?, includeSaved: Bool, fetchCalendarAsync: Bool = true) -> DayAgenda {
        let cal = Calendar.current
        let key = DayInfo.dayKey(for: date, calendar: cal)
        let home = DaypadConfig.fridayHome()

        let (reminders, morningBrief, eveningWrap) = readProactive(home: home, date: date, dayKey: key, calendar: cal)
        let savedGem = includeSaved ? pickSavedGem(home: home, dayKey: key) : nil
        let accounts = connectedCalendarAccounts(home: home)

        let events: [CalendarAgendaItem] = lock.withLock {
            if let cached = eventCache[key], Date().timeIntervalSince(cached.fetchedAt) < 300 {
                return cached.events
            }
            return eventCache[key]?.events ?? []
        }

        if fetchCalendarAsync && !accounts.isEmpty && !isOffline {
            refreshCalendarIfNeeded(home: home, date: date, dayKey: key)
        }

        return DayAgenda(
            dayKey: key,
            events: events,
            reminders: reminders,
            morningBrief: morningBrief,
            eveningWrap: eveningWrap,
            savedGem: savedGem,
            redPenNote: redPenNote,
            calendarConnected: !accounts.isEmpty
        )
    }

    func refreshCalendarSync(for date: Date) -> [CalendarAgendaItem] {
        let cal = Calendar.current
        let key = DayInfo.dayKey(for: date, calendar: cal)
        let home = DaypadConfig.fridayHome()
        guard !isOffline else { return [] }
        let fetched = fetchCalendarEvents(home: home, date: date, calendar: cal)
        lock.withLock {
            eventCache[key] = CachedEvents(fetchedAt: Date(), events: fetched)
        }
        return fetched
    }

    func invalidateCache() {
        lock.withLock {
            eventCache.removeAll()
        }
    }

    private func readProactive(
        home: URL,
        date: Date,
        dayKey: String,
        calendar: Calendar
    ) -> ([ReminderAgendaItem], String?, String?) {
        let url = home.appendingPathComponent("proactive.json")
        guard let data = try? Data(contentsOf: url) else { return ([], nil, nil) }

        let decoder = JSONDecoder()
        let store: ProactiveStore
        if let s = try? decoder.decode(ProactiveStore.self, from: data) {
            store = s
        } else {
            let isoDecoder = JSONDecoder()
            isoDecoder.dateDecodingStrategy = .iso8601
            guard let s = try? isoDecoder.decode(ProactiveStore.self, from: data) else {
                return ([], nil, nil)
            }
            store = s
        }

        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "en_US_POSIX")
        timeFmt.dateFormat = "HH:mm"

        let targetDayStart = calendar.startOfDay(for: date)
        let targetWeekday = calendar.component(.weekday, from: date)

        var matched: [(Date, ReminderAgendaItem)] = []
        for r in store.reminders ?? [] {
            let rep = r.repeat ?? "none"
            let remDayStart = calendar.startOfDay(for: r.at)
            let matchesDay: Bool
            if calendar.isDate(r.at, inSameDayAs: date) {
                matchesDay = true
            } else if targetDayStart >= remDayStart && rep == "daily" {
                matchesDay = true
            } else if targetDayStart >= remDayStart && rep == "weekly"
                        && calendar.component(.weekday, from: r.at) == targetWeekday {
                matchesDay = true
            } else {
                matchesDay = false
            }

            if matchesDay {
                matched.append((
                    r.at,
                    ReminderAgendaItem(
                        id: r.id,
                        time: timeFmt.string(from: r.at),
                        text: r.text,
                        repeatRule: rep,
                        isPrompt: r.prompt ?? false
                    )
                ))
            }
        }
        matched.sort { $0.0 < $1.0 }

        var morningBrief: String?
        var eveningWrap: String?
        for msg in (store.history ?? []).reversed() {
            if DayInfo.dayKey(for: msg.at, calendar: calendar) != dayKey { continue }
            if msg.kind == "morning" && morningBrief == nil {
                morningBrief = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if msg.kind == "evening" && eveningWrap == nil {
                eveningWrap = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        return (matched.map(\.1), morningBrief, eveningWrap)
    }

    private func pickSavedGem(home: URL, dayKey: String) -> SavedGemItem? {
        let notesDir = home.appendingPathComponent("memory/notes", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: notesDir, includingPropertiesForKeys: nil) else {
            return nil
        }

        var saved: [SavedGemItem] = []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "md" {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            guard let parsed = parseSavedNote(text) else { continue }
            saved.append(parsed)
        }
        guard !saved.isEmpty else { return nil }

        var hash: UInt64 = 14695981039346656037
        for byte in dayKey.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return saved[Int(hash % UInt64(saved.count))]
    }

    private func parseSavedNote(_ content: String) -> SavedGemItem? {
        guard content.hasPrefix("---") else { return nil }
        let lines = content.components(separatedBy: .newlines)
        var frontmatter: [String: String] = [:]
        var bodyStart = 0
        for idx in 1..<lines.count {
            let line = lines[idx]
            if line.trimmingCharacters(in: .whitespaces) == "---" {
                bodyStart = idx + 1
                break
            }
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                var val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                    val = String(val.dropFirst().dropLast())
                }
                frontmatter[key] = val
            }
        }
        guard frontmatter["kind"]?.lowercased() == "saved" else { return nil }
        let title = frontmatter["title"] ?? ""
        let collection = frontmatter["collection"] ?? "Saved"
        let source = frontmatter["source"] ?? ""
        let body = lines[bodyStart...].joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = title.isEmpty ? String(body.prefix(48)) : title
        guard !displayTitle.isEmpty else { return nil }
        let snippet = String(body.prefix(96))
        return SavedGemItem(title: displayTitle, collection: collection, source: source, snippet: snippet)
    }

    private func readSecrets(home: URL) -> [String: String] {
        let url = home.appendingPathComponent("secrets.json")
        guard let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func connectedCalendarAccounts(home: URL) -> [String] {
        let secrets = readSecrets(home: home)
        let raw = secrets["google-calendar-accounts"] ?? ""
        return raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty && !(secrets["google-calendar-refresh:\($0)"] ?? "").isEmpty }
    }

    private func refreshCalendarIfNeeded(home: URL, date: Date, dayKey: String) {
        let shouldStart: Bool = lock.withLock {
            if let cached = eventCache[dayKey], Date().timeIntervalSince(cached.fetchedAt) < 300 {
                return false
            }
            if inFlightDays.contains(dayKey) { return false }
            inFlightDays.insert(dayKey)
            return true
        }
        guard shouldStart else { return }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let fetched = self.fetchCalendarEvents(home: home, date: date, calendar: .current)
            self.lock.withLock {
                self.eventCache[dayKey] = CachedEvents(fetchedAt: Date(), events: fetched)
                self.inFlightDays.remove(dayKey)
            }
            DispatchQueue.main.async {
                self.onAgendaUpdated?(dayKey)
            }
        }
    }

    private func fetchCalendarEvents(home: URL, date: Date, calendar: Calendar) -> [CalendarAgendaItem] {
        let secrets = readSecrets(home: home)
        let accounts = connectedCalendarAccounts(home: home)
        guard !accounts.isEmpty else { return [] }

        let dayStart = calendar.startOfDay(for: date)
        let dayEnd = dayStart.addingTimeInterval(86_400)
        let isoUTC = ISO8601DateFormatter()
        isoUTC.timeZone = TimeZone(identifier: "UTC")
        isoUTC.formatOptions = [.withInternetDateTime]

        let timeMin = isoUTC.string(from: dayStart)
        let timeMax = isoUTC.string(from: dayEnd)

        var results: [(Date, CalendarAgendaItem)] = []
        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "en_US_POSIX")
        timeFmt.dateFormat = "HH:mm"

        let isoParse = ISO8601DateFormatter()
        isoParse.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoFallback = ISO8601DateFormatter()

        for account in accounts {
            guard let token = accessToken(for: account, secrets: secrets) else { continue }
            var comps = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events")!
            comps.queryItems = [
                URLQueryItem(name: "timeMin", value: timeMin),
                URLQueryItem(name: "timeMax", value: timeMax),
                URLQueryItem(name: "singleEvents", value: "true"),
                URLQueryItem(name: "orderBy", value: "startTime"),
                URLQueryItem(name: "maxResults", value: "12"),
            ]
            guard let url = comps.url else { continue }
            var req = URLRequest(url: url, timeoutInterval: 8)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            guard let (data, status) = syncHTTP(req), (200..<300).contains(status),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let items = obj["items"] as? [[String: Any]] else { continue }

            for item in items {
                if (item["status"] as? String) == "cancelled" { continue }
                let title = ((item["summary"] as? String) ?? "(Untitled)").trimmingCharacters(in: .whitespacesAndNewlines)
                let startObj = item["start"] as? [String: Any] ?? [:]
                if let dt = startObj["dateTime"] as? String,
                   let parsed = isoParse.date(from: dt) ?? isoFallback.date(from: dt) {
                    results.append((parsed, CalendarAgendaItem(
                        time: timeFmt.string(from: parsed),
                        title: title,
                        account: account,
                        allDay: false
                    )))
                } else if startObj["date"] as? String != nil {
                    results.append((dayStart, CalendarAgendaItem(
                        time: "All day",
                        title: title,
                        account: account,
                        allDay: true
                    )))
                }
            }
        }

        results.sort { $0.0 < $1.0 }
        return results.map(\.1)
    }

    private func accessToken(for account: String, secrets: [String: String]) -> String? {
        if let cached = lock.withLock({ tokenCache[account] }), cached.expires > Date().addingTimeInterval(60) {
            return cached.token
        }
        let domain = account.split(separator: "@").last.map(String.init) ?? ""
        guard let refresh = secrets["google-calendar-refresh:\(account)"], !refresh.isEmpty,
              let clientId = secrets["google-client-id:\(domain)"], !clientId.isEmpty else {
            return nil
        }
        let clientSecret = secrets["google-client-secret:\(domain)"] ?? ""

        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let form: [(String, String)] = [
            ("grant_type", "refresh_token"),
            ("refresh_token", refresh),
            ("client_id", clientId),
            ("client_secret", clientSecret),
        ]
        let body = form.map { k, v in
            "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? v)"
        }.joined(separator: "&")
        req.httpBody = Data(body.utf8)

        guard let (data, status) = syncHTTP(req), (200..<300).contains(status),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let token = obj["access_token"] as? String, !token.isEmpty else {
            return nil
        }
        let expiresIn = (obj["expires_in"] as? NSNumber)?.doubleValue ?? 3000
        lock.withLock {
            tokenCache[account] = TokenCache(token: token, expires: Date().addingTimeInterval(expiresIn))
        }
        return token
    }

    private func syncHTTP(_ request: URLRequest) -> (Data, Int)? {
        let sem = DispatchSemaphore(value: 0)
        var result: (Data, Int)?
        URLSession.shared.dataTask(with: request) { data, resp, _ in
            if let data, let http = resp as? HTTPURLResponse {
                result = (data, http.statusCode)
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 9)
        return result
    }
}
