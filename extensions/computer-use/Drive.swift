import AppKit

final class Drive: @unchecked Sendable {
    static let shared = Drive()

    private let lock = NSLock()
    private var driving = false
    private var stopped: String?
    private var movedAt = Date.distantPast
    private var quietUntil = Date.distantPast
    private var pauses = 0
    private let hold = InputHold()
    private let practice = ProcessInfo.processInfo.environment["FRIDAY_PRACTICE_DESK"] != nil

    private static let maxSteps = 40
    private static let maxSeconds = 300.0
    private static let rest = 0.8

    private init() {
        hold.escape = { [weak self] in self?.stop("you pressed Escape") }
        hold.moved = { [weak self] in self?.userMoved() }
    }

    func stop(_ reason: String) {
        let stopping: Bool = lock.withLock {
            guard driving, stopped == nil else { return false }
            stopped = reason
            return true
        }
        guard stopping else { return }
        DispatchQueue.main.async { self.hold.stop() }
        _ = host(["op": "cancel"])
        log("stopping: \(reason)")
    }

    private func userMoved() {
        lock.withLock {
            let now = Date()
            guard driving, now > quietUntil else { return }
            if now.timeIntervalSince(movedAt) > Self.rest { pauses += 1 }
            movedAt = now
        }
    }

    private var ending: String? { lock.withLock { stopped } }

    private func log(_ text: String) {
        _ = host(["op": "log", "text": "computer use: \(text)"])
    }

    func run(_ wanted: String, spoken: Bool) -> JSON {
        let goal = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { return ["error": "Say what you would do in the goal."] }
        let free: Bool = lock.withLock {
            guard !driving else { return false }
            driving = true
            stopped = nil
            movedAt = .distantPast
            quietUntil = .distantPast
            pauses = 0
            return true
        }
        guard free else { return ["error": "You are already driving."] }
        defer {
            lock.withLock { driving = false }
            DispatchQueue.main.async {
                self.hold.stop()
                Card.hide()
            }
            _ = host(["op": "status", "text": ""])
        }
        let provider = host(["op": "provider"])
        guard provider["available"] as? Bool == true else {
            return ["error": provider["local"] as? Bool == true
                ? "Screen control is not available in local mode."
                : "Screen control requires Friday Cloud, an OpenAI key or a Gemini API key in Account settings."]
        }
        if !spoken, !practice {
            log("offered: \(goal)")
            guard Card.ask(goal) else { return ["error": "They chose to do it themselves. Guide them instead."] }
        }
        return drive(goal, openAI: provider["openAI"] as? Bool == true, spoken: spoken)
    }

    private func capture(_ maxWidth: Double, _ quality: Double) -> Data? {
        (host(["op": "capture", "maxWidth": maxWidth, "quality": quality])["jpeg"] as? String).flatMap { Data(base64Encoded: $0) }
    }

    private func drive(_ goal: String, openAI: Bool, spoken: Bool) -> JSON {
        if !practice {
            if !hold.start() { log("no event tap, so the user's mouse stays free") }
            DispatchQueue.main.async { Card.driving(goal) }
        }
        log("begin: \(goal)")
        guard var shot = capture(1440, 0.7) else { return ["error": "I can't see the screen right now."] }
        var size = Self.pixels(shot)
        var contents: [JSON] = [["role": "user", "parts": [["text": "Goal: \(goal)" + (openAI ? "\nThe screenshot is \(Int(size.width))x\(Int(size.height)) pixels." : "")], Self.image(shot)]]]
        let began = Date()
        var actions = 0
        var summary = ""
        var reached = false
        var ended = ""
        steps: for _ in 0..<Self.maxSteps {
            if Date().timeIntervalSince(began) > Self.maxSeconds { ended = "it took too long"; break }
            if let ending { ended = ending; break }
            let reply = host(["op": "generate", "body": [
                "systemInstruction": ["parts": [["text": Self.instruction(openAI: openAI)]]],
                "contents": contents,
                "tools": Self.tools(openAI: openAI),
                "generationConfig": ["thinkingConfig": ["thinkingLevel": "LOW"]],
            ] as JSON])
            if let ending { ended = ending; break }
            guard let turn = reply["turn"] as? JSON, let parts = turn["parts"] as? [JSON], !parts.isEmpty else {
                ended = (reply["error"] as? String) ?? "no answer came back"
                break
            }
            let line = parts.compactMap { ($0["thought"] as? Bool) == true ? nil : $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            let calls = parts.compactMap { $0["functionCall"] as? JSON }
            guard !calls.isEmpty else {
                summary = line
                reached = true
                break
            }
            if spoken, !line.isEmpty { _ = host(["op": "say", "text": line]) }
            contents.append(turn)
            var results: [JSON] = []
            for call in calls {
                let name = (call["name"] as? String) ?? "", given = (call["args"] as? JSON) ?? [:]
                let arguments = openAI ? Self.normalized(given, size) : given
                if name == "finish" {
                    summary = (arguments["summary"] as? String) ?? ""
                    reached = (arguments["reached"] as? Bool) ?? false
                    break steps
                }
                while Date().timeIntervalSince(lock.withLock { movedAt }) < Self.rest, ending == nil { Thread.sleep(forTimeInterval: 0.1) }
                if let ending { ended = ending; break steps }
                _ = host(["op": "status", "text": (arguments["intent"] as? String) ?? name])
                log("\(name) \(String(decoding: (try? JSONSerialization.data(withJSONObject: arguments)) ?? Data(), as: UTF8.self))")
                var result: JSON
                var picture: Data?
                if name == "zoom" {
                    picture = zoomed(arguments)
                    result = picture == nil ? ["error": "Zoom needs x1, y1, x2, y2 from 0 to 1000, with x2 above x1 and y2 above y1."]
                        : ["status": "ok", "note": "This picture is only the enlarged region. Coordinates you give next are still for the full screenshot."]
                } else {
                    lock.withLock { quietUntil = .distantFuture }
                    result = host(["op": "act", "name": name, "arguments": arguments])
                    lock.withLock { quietUntil = Date().addingTimeInterval(0.6) }
                    actions += 1
                    _ = host(["op": "settle"])
                    if let ending { ended = ending; break steps }
                    guard let fresh = capture(1440, 0.7) else {
                        ended = "I couldn't see the screen after that step"
                        break steps
                    }
                    shot = fresh
                    size = Self.pixels(fresh)
                    picture = shot
                }
                result["url"] = "desktop"
                if openAI, name != "zoom" { result["screenshot_size"] = "\(Int(size.width))x\(Int(size.height)) pixels" }
                var response: JSON = ["name": name, "response": result]
                if let id = call["id"] { response["id"] = id }
                if let picture { response["parts"] = [Self.image(picture)] }
                results.append(["functionResponse": response])
            }
            contents.append(["role": "user", "parts": results])
            Self.forgetOldPictures(&contents, keep: (calls.last?["name"] as? String) == "zoom" ? 2 : 1)
        }
        if ended.isEmpty && summary.isEmpty { ended = "the step limit was reached" }
        let paused = lock.withLock { pauses }
        log("\(ended.isEmpty ? "finished" : "ended: \(ended)") after \(actions) actions, \(paused) mouse pauses, \(Int(Date().timeIntervalSince(began))) s: \(summary)")
        if !ended.isEmpty {
            return ["ok": true, "reached": false, "actions": actions, "note": "You stopped driving because \(ended). The mouse and keyboard are theirs again. Say that in one line and what is left."]
        }
        return ["ok": true, "reached": reached, "actions": actions, "summary": summary, "note": "You are done driving. Tell them the result in one line."]
    }

    private func zoomed(_ arguments: JSON) -> Data? {
        let number = { (key: String) in (arguments[key] as? NSNumber)?.doubleValue ?? 0 }
        let x1 = max(0, number("x1")), y1 = max(0, number("y1")), x2 = min(1000, number("x2")), y2 = min(1000, number("y2"))
        guard x2 - x1 >= 5, y2 - y1 >= 5, let sharp = capture(3456, 0.9),
              let image = NSBitmapImageRep(data: sharp)?.cgImage else { return nil }
        let width = Double(image.width), height = Double(image.height)
        let region = CGRect(x: x1 / 1000 * width, y: y1 / 1000 * height, width: (x2 - x1) / 1000 * width, height: (y2 - y1) / 1000 * height)
        guard let part = image.cropping(to: region) else { return nil }
        let scale = min(4, 1400 / region.width)
        let size = CGSize(width: (region.width * scale).rounded(), height: (region.height * scale).rounded())
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(part, in: CGRect(origin: .zero, size: size))
        return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) }
    }

    private static func image(_ jpeg: Data) -> JSON {
        ["inlineData": ["mimeType": "image/jpeg", "data": jpeg.base64EncodedString()]]
    }

    private static func forgetOldPictures(_ contents: inout [JSON], keep: Int) {
        let pictured = { (part: JSON) in part["inlineData"] != nil || (part["functionResponse"] as? JSON)?["parts"] != nil }
        var kept = 0
        for index in contents.indices.reversed() {
            guard let parts = contents[index]["parts"] as? [JSON], parts.contains(where: pictured) else { continue }
            kept += 1
            guard kept > keep else { continue }
            contents[index]["parts"] = parts.compactMap { part -> JSON? in
                if part["inlineData"] != nil { return nil }
                guard var response = part["functionResponse"] as? JSON else { return part }
                response["parts"] = nil
                var stripped = part
                stripped["functionResponse"] = response
                return stripped
            }
        }
    }

    private static func pixels(_ jpeg: Data) -> CGSize {
        guard let rep = NSBitmapImageRep(data: jpeg) else { return CGSize(width: 1000, height: 1000) }
        return CGSize(width: max(1, rep.pixelsWide), height: max(1, rep.pixelsHigh))
    }

    private static func normalized(_ arguments: JSON, _ size: CGSize) -> JSON {
        var result = arguments
        for (key, value) in arguments {
            guard let number = (value as? NSNumber)?.doubleValue else { continue }
            switch key {
            case "x", "start_x", "end_x", "x1", "x2": result[key] = number / size.width * 1000
            case "y", "start_y", "end_y", "y1", "y2": result[key] = number / size.height * 1000
            default: break
            }
        }
        return result
    }

    private static func tools(openAI: Bool) -> [JSON] {
        openAI ? [["functionDeclarations": actionDeclarations + extraTools]] : [["computerUse": ["environment": "ENVIRONMENT_DESKTOP"]], ["functionDeclarations": extraTools]]
    }

    private static let point: JSON = [
        "x": ["type": "NUMBER", "description": "Pixels from the left edge of the screenshot"],
        "y": ["type": "NUMBER", "description": "Pixels from the top edge of the screenshot"],
    ]

    private static func action(_ name: String, _ description: String, _ properties: JSON, _ required: [String]) -> JSON {
        let intent: JSON = ["intent": ["type": "STRING", "description": "A few words on what this action is for"]]
        return ["name": name, "description": description,
                "parameters": ["type": "OBJECT", "properties": properties.merging(intent) { $1 }, "required": required]]
    }

    private static let actionDeclarations: [JSON] = [
        action("click", "Left-click a point.", point, ["x", "y"]),
        action("double_click", "Double-click a point.", point, ["x", "y"]),
        action("right_click", "Right-click a point.", point, ["x", "y"]),
        action("move", "Move the pointer to a point without clicking.", point, ["x", "y"]),
        action("drag_and_drop", "Drag from one point to another.",
               ["start_x": ["type": "NUMBER"], "start_y": ["type": "NUMBER"], "end_x": ["type": "NUMBER"], "end_y": ["type": "NUMBER"]],
               ["start_x", "start_y", "end_x", "end_y"]),
        action("type", "Type text into the focused field.",
               ["text": ["type": "STRING"], "press_enter": ["type": "BOOLEAN", "description": "Press return after typing"]], ["text"]),
        action("hotkey", "Press a key or key combination, for example [\"cmd\", \"l\"].",
               ["keys": ["type": "ARRAY", "items": ["type": "STRING"]]], ["keys"]),
        action("scroll", "Scroll at a point.",
               point.merging(["direction": ["type": "STRING", "enum": ["up", "down", "left", "right"]],
                              "magnitude_in_wheel_clicks": ["type": "NUMBER"]]) { $1 }, ["x", "y", "direction"]),
        action("wait", "Wait for the screen to change.", ["seconds": ["type": "NUMBER"]], ["seconds"]),
    ]

    private static let extraTools: [JSON] = [
        ["name": "zoom", "description": "Look closer at one part of the screen before acting on a small or crowded target. Returns that region enlarged.",
         "parameters": ["type": "OBJECT", "properties": ["x1": ["type": "NUMBER"], "y1": ["type": "NUMBER"], "x2": ["type": "NUMBER"], "y2": ["type": "NUMBER"]],
                        "required": ["x1", "y1", "x2", "y2"]]],
        ["name": "finish", "description": "Call when the goal is reached, or when it cannot be reached.",
         "parameters": ["type": "OBJECT", "properties": ["summary": ["type": "STRING", "description": "One sentence: what you did, or what stopped you"],
                                                           "reached": ["type": "BOOLEAN"]], "required": ["summary", "reached"]]],
    ]

    private static func instruction(openAI: Bool) -> String {
        guard openAI else { return instruction }
        return instruction.replacingOccurrences(of: "Coordinates run from 0 to 1000 from the left and the top of the screenshot.",
                                                with: "Coordinates are pixels of the latest full screenshot, counted from its top-left corner; its size is given with it. Zoom takes the same pixel coordinates.")
    }

    private static let instruction = """
        You drive this Mac for its user toward one goal, one action at a time. After every action you get a fresh screenshot; act only on what it shows.
        Coordinates run from 0 to 1000 from the left and the top of the screenshot. Aim at the middle of the control.
        This is macOS. In hotkey use the names cmd, ctrl, option, shift, return, escape, tab, space, delete, up, down, left, right and single letters.
        Before clicking a small or crowded target such as a tab, a toolbar icon or a menu row, call zoom on its area and read the enlarged picture.
        Before typing, check that the right window and the right field have focus. Click the field first when you are not sure.
        After each action, check on the new screenshot that it did what you meant. Never repeat an action that changed nothing: try another way.
        Stop and call finish with reached false when a dialog asks for a decision, a password or a payment, or when the goal needs a choice only the user can make.
        Do not send messages, delete things or buy anything unless the goal says so in those words.
        With each group of actions, write one short sentence of at most eight words, in the language of the goal, saying what you are doing; it is read aloud to the user.
        Call finish as soon as the goal is reached.
        """
}
