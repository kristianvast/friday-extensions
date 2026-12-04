import Foundation

typealias JSON = [String: Any]
public typealias Host = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

nonisolated(unsafe) private var hostCallback: Host?

@_cdecl("friday_plugin_host")
public func fridayPluginHost(_ callback: @escaping Host) {
    hostCallback = callback
}

func host(_ request: JSON) -> JSON {
    guard let hostCallback, let data = try? JSONSerialization.data(withJSONObject: request),
          let reply = String(decoding: data, as: UTF8.self).withCString({ hostCallback($0) }) else { return ["error": "Friday is not connected."] }
    defer { free(reply) }
    return (try? JSONSerialization.jsonObject(with: Data(String(cString: reply).utf8))) as? JSON ?? [:]
}

private let lock = NSLock()
nonisolated(unsafe) private var process: Process?
nonisolated(unsafe) private var owner: String?

private func start(_ lease: String) throws -> JSON {
    let fm = FileManager.default
    let env = ProcessInfo.processInfo.environment
    let runtime = env["FRIDAY_LOCAL_RUNTIME"].map { URL(fileURLWithPath: $0) } ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".friday-local")
    try fm.createDirectory(at: runtime, withIntermediateDirectories: true)
    let log = runtime.appendingPathComponent("server.log")
    let model = "mlx-community/Qwen3.5-9B-4bit", vision = "mlx-community/Qwen3.5-2B-4bit"
    let port = "8080", visionPort = "8081"
    let task = Process(), events = Pipe()
    task.executableURL = URL(fileURLWithPath: "/bin/bash")
    task.arguments = ["-c", runtimeScript]
    task.environment = env.merging(["PATH": "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin"),
                                    "RUNTIME": runtime.path, "MODEL": model, "VISION_MODEL": vision, "LOG": log.path,
                                    "PORT": port, "VISION_PORT": visionPort]) { _, new in new }
    task.standardOutput = events
    try task.run()
    let previous: Process? = lock.withLock {
        let old = process
        process = task
        owner = lease
        return old
    }
    if let previous, previous.isRunning { previous.terminate(); previous.waitUntilExit() }
    Task.detached {
        defer { try? events.fileHandleForReading.close() }
        do {
            for try await line in events.fileHandleForReading.bytes.lines {
                if line == "warming" { _ = host(["op": "status", "lease": lease, "text": "Warming local models…"]) }
                if line == "ready" {
                    let reply = host(["op": "model", "lease": lease, "url": "http://127.0.0.1:\(port)/v1", "model": model,
                                      "visionURL": "http://127.0.0.1:\(visionPort)/v1", "visionModel": vision])
                    if let error = reply["error"] as? String {
                        _ = host(["op": "status", "lease": lease, "text": error])
                        if task.isRunning { task.terminate() }
                    } else { _ = host(["op": "status", "lease": lease, "text": "Local models ready. Friday is using this Mac."]) }
                }
            }
        } catch { if task.isRunning { task.terminate() } }
        task.waitUntilExit()
        let stillOwned = lock.withLock { () -> Bool in
            guard owner == lease else { return false }
            process = nil
            owner = nil
            return true
        }
        guard stillOwned else { return }
        _ = host(["op": "model", "lease": lease])
        _ = host(["op": "status", "lease": lease, "text": "Local models stopped. See \(log.path)."])
    }
    return ["note": "Loading local models; downloading missing files…"]
}

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? JSON ?? [:]
    var reply: JSON = [:]
    switch input["op"] as? String {
    case "describe": reply = ["tools": [], "uses": ["provider"]]
    case "load":
        if let lease = input["lease"] as? String {
            do { reply = try start(lease) } catch { reply = ["error": error.localizedDescription] }
        }
    case "unload":
        let active: (Process?, String?) = lock.withLock {
            let pair = (process, owner)
            process = nil
            owner = nil
            return pair
        }
        if let lease = active.1 { _ = host(["op": "model", "lease": lease]) }
        if let running = active.0, running.isRunning { running.terminate(); running.waitUntilExit() }
    default: break
    }
    return strdup(String(decoding: try! JSONSerialization.data(withJSONObject: reply), as: UTF8.self))
}
