import Foundation

enum Cloud {
    static let turnLimit: Double = 6 * 3600

    static func turn(_ arguments: [String], folder: String) -> JSON {
        do {
            let response = try post(try body(arguments, folder: folder))
            if let changed = response["changedTarGz"] as? String, !changed.isEmpty, let data = Data(base64Encoded: changed) {
                try? untar(data, into: folder)
            }
            var inner = response["turn"] as? JSON ?? [:]
            if let session = response["sessionId"] as? String { inner["threadId"] = session }
            return ["turn": inner]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    private static func body(_ arguments: [String], folder: String) throws -> JSON {
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        switch arguments.first {
        case "start":
            var body: JSON = ["action": "start", "goal": arguments.count > 2 ? arguments[2] : "", "folderTarGz": try tar(folder).base64EncodedString()]
            if let agent = value("--provider") { body["agent"] = agent }
            return body
        case "send":
            return ["action": "send", "sessionId": arguments[1], "message": arguments.count > 2 ? arguments[2] : ""]
        case "answer":
            var body: JSON = ["action": "answer", "sessionId": arguments[1], "requestId": value("--request") ?? ""]
            if let decision = value("--decision") {
                body["decision"] = decision
                if let feedback = value("--feedback") { body["feedback"] = feedback }
            } else if let answers = value("--answers"), let parsed = try? JSONSerialization.jsonObject(with: Data(answers.utf8)) {
                body["answers"] = parsed
            }
            return body
        default:
            throw failure("Unsupported cloud action.")
        }
    }

    private static func post(_ body: JSON) throws -> JSON {
        let account = host(["op": "account"])
        guard let gateway = (account["gateway"] as? String).flatMap(URL.init(string:)), let token = account["token"] as? String else {
            throw failure(account["error"] as? String ?? "Sign in to Friday Cloud first.")
        }
        var request = URLRequest(url: gateway.appendingPathComponent("v1/cloud"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = turnLimit
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: (Data?, URLResponse?, Error?)
        URLSession.shared.dataTask(with: request) { data, response, error in
            result = (data, response, error)
            done.signal()
        }.resume()
        done.wait()
        if let error = result.2 { throw error }
        let json = (result.0.flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? JSON ?? [:]
        if let http = result.1 as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw failure(json["error"] as? String ?? "Cloud hand-off failed (\(http.statusCode)).")
        }
        return json
    }

    private static func tar(_ folder: String) throws -> Data {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("friday-up-\(UUID().uuidString).tgz")
        defer { try? FileManager.default.removeItem(at: out) }
        guard run(["czf", out.path, "-C", folder, "."]) else { throw failure("Could not package the project folder.") }
        return try Data(contentsOf: out)
    }

    private static func untar(_ data: Data, into folder: String) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("friday-down-\(UUID().uuidString).tgz")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        _ = run(["xzf", file.path, "-C", folder])
    }

    private static func run(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = arguments
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "CloudHandoff", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
