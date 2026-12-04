import Foundation

enum ManimRenderError: LocalizedError, Equatable, Sendable {
    case timedOut(seconds: Int)
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .timedOut(let seconds): return "ManimGL render timed out after \(seconds) seconds."
        case .cancelled: return "Animation cancelled."
        case .failed(let detail): return detail
        }
    }
}

final class LocalManimBackend: @unchecked Sendable {
    private let lock = NSLock()
    private var active: Process?
    private var cancelled = false
    private let runtime: URL
    private let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("friday-animations-\(UUID().uuidString)")

    init(runtime: URL? = nil) {
        let override = ProcessInfo.processInfo.environment["FRIDAY_MANIM_RUNTIME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        self.runtime = runtime ?? override ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".friday-manim")
    }

    deinit { try? FileManager.default.removeItem(at: scratch) }

    var isCancelled: Bool { lock.withLock { cancelled } }

    func checkCancellation() throws {
        if isCancelled { throw ManimRenderError.cancelled }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let active, active.isRunning { active.terminate() }
        }
    }

    func checkRuntime() throws -> Bool {
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data(renderScript.utf8).write(to: scratch.appendingPathComponent("manim-render.sh"))
        let (status, output) = try run(["check"], timeout: 15)
        if status == 0 { return true }
        if status == 1 { return false }
        throw ManimRenderError.failed(Self.cleanError(output))
    }

    func prepare(installing: () -> Void) throws {
        guard try !checkRuntime() else { return }
        try checkCancellation()
        installing()
        let (status, output) = try run(["setup"], timeout: 300)
        guard status == 0 else { throw ManimRenderError.failed("Could not install the Animations engine (~200 MB): \(Self.cleanError(output))") }
    }

    func render(_ code: String) throws -> URL {
        let scene = scratch.appendingPathComponent("scene.py")
        let movie = scratch.appendingPathComponent("animation.mov")
        try? FileManager.default.removeItem(at: movie)
        try Data(code.utf8).write(to: scene)
        let (status, output) = try run(["render", scene.path, "FridayScene", movie.path], timeout: 35)
        guard status == 0, FileManager.default.fileExists(atPath: movie.path) else {
            let detail = Self.cleanError(output)
            throw ManimRenderError.failed(detail.isEmpty ? "ManimGL render failed (exit \(status))." : detail)
        }
        let clips = runtime.appendingPathComponent("clips")
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        let saved = clips.appendingPathComponent("\(UUID().uuidString).mov")
        try FileManager.default.moveItem(at: movie, to: saved)
        return saved
    }

    private func run(_ arguments: [String], timeout: Int) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scratch.appendingPathComponent("manim-render.sh").path] + arguments
        var env = ProcessInfo.processInfo.environment
        env["FRIDAY_MANIM_RUNTIME"] = runtime.path
        env["TMPDIR"] = scratch.path
        process.environment = env
        let log = scratch.appendingPathComponent("render.log")
        try Data().write(to: log)
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        process.standardOutput = output
        process.standardError = output

        try lock.withLock {
            if cancelled { throw ManimRenderError.cancelled }
            try process.run()
            active = process
        }
        let deadline = DispatchTime.now() + .seconds(timeout)
        let timer = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                if self.active === process, process.isRunning { process.terminate() }
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: deadline, execute: timer)
        process.waitUntilExit()
        timer.cancel()
        lock.withLock { active = nil }
        try checkCancellation()
        if process.terminationStatus != 0, DispatchTime.now() >= deadline {
            throw ManimRenderError.timedOut(seconds: timeout)
        }
        return (process.terminationStatus, (try? String(contentsOf: log, encoding: .utf8)) ?? "")
    }

    static func cleanError(_ raw: String) -> String {
        let stripped = raw.replacingOccurrences(of: #"\u{001B}\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
        let lines = stripped
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter {
                !$0.isEmpty
                    && !$0.contains("%|")
                    && !$0.contains("it/s]")
                    && !$0.hasPrefix("Animation ")
                    && !$0.contains("pkg_resources is deprecated")
            }
        return lines.suffix(18).joined(separator: "\n")
    }
}
