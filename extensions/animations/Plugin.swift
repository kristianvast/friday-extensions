import AppKit

typealias JSON = [String: Any]
public typealias Host = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

private let hostLock = NSLock()
nonisolated(unsafe) private var hostCallback: Host?
private let instructions = "For an animated math, graph, algorithm, physics, or 3Blue1Brown-style explanation, call animations_animate instead of draw. Keep draw for quick illustrations, holograms, and pointing at the UI. By voice say a brief intro, then speak the narration as it arrives without calling other tools."

@_cdecl("friday_plugin_host")
public func fridayPluginHost(_ callback: @escaping Host) {
    hostLock.withLock { hostCallback = callback }
}

private func host(_ request: JSON) -> JSON {
    guard let callback = hostLock.withLock({ hostCallback }),
          let data = try? JSONSerialization.data(withJSONObject: request),
          let reply = String(decoding: data, as: UTF8.self).withCString({ callback($0) }) else {
        return ["error": "Friday is not connected."]
    }
    defer { free(reply) }
    return (try? JSONSerialization.jsonObject(with: Data(String(cString: reply).utf8))) as? JSON ?? [:]
}

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? JSON ?? [:]
    let reply: JSON
    switch input["op"] as? String {
    case "describe":
        reply = [
            "instructions": instructions,
            "uses": ["model", "voice"],
            "tools": [[
                "name": "animations_animate",
                "description": "Render and play a transparent Manim animation over the desktop, with math, graphs, algorithms, physics, or animated visual proofs. First use sets up the local engine (~200 MB).",
                "narrates": true,
                "parameters": ["type": "object", "properties": ["request": ["type": "string", "description": "What to animate and explain, in the user's words"]], "required": ["request"]],
            ]],
        ]
    case "call" where input["tool"] as? String == "animations_animate":
        let text = (input["arguments"] as? JSON)?["request"] as? String ?? ""
        reply = Animations.shared.run(text.trimmingCharacters(in: .whitespacesAndNewlines), spoken: input["spoken"] as? Bool == true)
    case "stop":
        Animations.shared.stop()
        reply = [:]
    default:
        reply = ["error": "Unknown Animations request."]
    }
    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}

private final class Animations: @unchecked Sendable {
    static let shared = Animations()
    private let lock = NSLock()
    private var active: LocalManimBackend?
    private var generating = false

    func stop() {
        lock.withLock {
            active?.cancel()
            if generating { _ = host(["op": "cancel"]) }
            DispatchQueue.main.async { ManimOverlay.shared.clear() }
        }
    }

    func run(_ request: String, spoken: Bool) -> JSON {
        guard !request.isEmpty else { return ["error": "Say what you want to animate."] }
        guard !Thread.isMainThread else { return ["error": "Run Animations from a background thread."] }
        let backend = LocalManimBackend()
        guard lock.withLock({
            guard active == nil else { return false }
            active = backend
            return true
        }) else { return ["error": "An animation is already in progress."] }
        defer {
            _ = host(["op": "status", "text": ""])
            lock.withLock { active = nil }
        }

        do {
            try backend.prepare { _ = host(["op": "status", "text": "Installing the Animations engine (~200 MB)…"]) }
            _ = host(["op": "status", "text": "Writing the animation…"])
            var spec = try generate(request, backend: backend)
            _ = host(["op": "status", "text": "Rendering the animation…"])
            let video: URL
            do {
                video = try backend.render(spec.code)
            } catch {
                try backend.checkCancellation()
                _ = host(["op": "status", "text": "Simplifying the animation and trying again…"])
                let feedback = "The previous scene failed: \(error.localizedDescription)\nSimplify the scene and return the entire corrected JSON.\nPrevious code:\n\(spec.code)"
                spec = try generate(request, feedback: feedback, backend: backend)
                video = try backend.render(spec.code)
            }
            let played = DispatchQueue.main.sync {
                guard !backend.isCancelled,
                      let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return false }
                return ManimOverlay.shared.play(url: video, on: screen)
            }
            try backend.checkCancellation()
            guard played else { throw ManimRenderError.failed("Could not open the transparent animation overlay.") }

            var result: JSON = ["ok": true, "title": spec.title, "video": video.path]
            if spoken {
                for line in spec.narration {
                    try backend.checkCancellation()
                    _ = host(["op": "say", "text": line])
                }
                try backend.checkCancellation()
                result["summary"] = "The animation is on screen."
            } else {
                result["message"] = "The animation is playing on screen."
                result["lines"] = spec.narration
            }
            return result
        } catch {
            return ["error": backend.isCancelled ? ManimRenderError.cancelled.localizedDescription : error.localizedDescription]
        }
    }

    private func generate(_ request: String, feedback: String? = nil, backend: LocalManimBackend) throws -> ManimSceneSpec {
        try lock.withLock {
            try backend.checkCancellation()
            generating = true
        }
        defer { lock.withLock { generating = false } }
        let prompt = "Create a clear, memorable GPU-rendered ManimGL animation explaining:\n\(request)" + (feedback.map { "\n\n" + $0 } ?? "")
        let reply = host(["op": "generate", "body": [
            "systemInstruction": ["parts": [["text": ManimSceneSpec.systemPrompt]]],
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "generationConfig": ["responseMimeType": "application/json", "thinkingConfig": ["thinkingLevel": "LOW"]],
        ]])
        try backend.checkCancellation()
        if let message = reply["error"] as? String { throw ManimRenderError.failed(message) }
        let parts = (reply["turn"] as? JSON)?["parts"] as? [JSON] ?? []
        let text = parts.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
        return try ManimSceneSpec.parse(text, request: request)
    }
}

struct ManimSceneSpec {
    let title: String
    let narration: [String]
    let code: String

    static func parse(_ raw: String, request: String) throws -> Self {
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"), start <= end,
              let json = (try? JSONSerialization.jsonObject(with: Data(raw[start...end].utf8))) as? JSON else {
            throw ManimRenderError.failed("The model did not return a JSON animation scene.")
        }
        let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? String(request.prefix(48))
        let code = stripCodeFence(json["code"] as? String ?? "")
        let lines = (json["narration"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard code.contains("class FridayScene(") else {
            throw ManimRenderError.failed("The generated ManimGL script did not define FridayScene.")
        }
        let name = title.isEmpty ? "Manim animation" : title
        return Self(title: name, narration: lines.isEmpty ? ["Here is an animation of \(name)."] : lines, code: code)
    }

    private static func stripCodeFence(_ text: String) -> String {
        var lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        if lines.first?.hasPrefix("```") == true { lines.removeFirst() }
        if lines.last?.hasPrefix("```") == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    static let systemPrompt = """
        You write clean, self-contained ManimGL v1.7 (3b1b GPU OpenGL) Python animations that play transparently over the user's macOS desktop while Friday narrates.
        Reply with valid JSON only, with keys:
        - "title": short 3 to 5 word title
        - "narration": array of 2 to 4 short spoken sentences (each under 16 words, in the user's language) explaining what the animation shows
        - "code": complete Python source defining `class FridayScene(Scene):`

        Strict ManimGL v1.7 GPU rules:
        1. Start with `from manimlib import *` (add `import numpy as np` if needed). `MathTypst`, `Typst`, and `Create` (= `ShowCreation`) are pre-imported by Friday's prelude. Never import os, sys, subprocess, or load external files.
        2. NEVER use `Tex`, `MathTex`, or LaTeX — LaTeX is NOT installed. For ALL math formulas use `MathTypst(r"...", font_size=52, color=WHITE)` (Typst math syntax: `a^2 + b^2 = c^2`, `e^(i pi) + 1 = 0`, `bold(F)(bold(r)) = nabla times bold(A)`, `sum_(n=1)^oo 1/n^2 = pi^2/6`, `(a)/(b)` for fractions). For plain text/titles use `Text("...", font_size=38, color=WHITE)`.
        3. Real GPU 3D is supported natively in `Scene`! Use `frame = self.camera.frame`, `frame.set_euler_angles(theta=-35 * DEGREES, phi=65 * DEGREES)`, `frame.animate.increment_theta(60 * DEGREES)`, `Sphere`, `Torus`, `Cube`, `Cylinder`, `Cone`, `SurfaceMesh`, `ParametricSurface`, `ParametricCurve`, `ThreeDAxes`, `Vector`, `GlowDot`. Call `mob.fix_in_frame()` on 2D HUD titles and equations in 3D scenes so they stay flat and legible. Do NOT call Manim-Community-only methods like `set_camera_orientation`, `begin_ambient_camera_rotation`, `add_fixed_in_frame_mobjects`, or `Arrow3D`.
        4. The video renders with `-t` (transparent alpha background) directly over the desktop. Never draw an opaque full-screen background rectangle.
        5. Make visuals luminous and high-contrast (3Blue1Brown style): use WHITE, TEAL_B, BLUE_B, YELLOW, GOLD, GREEN_B, RED_B, PURPLE_B; crisp strokes (`stroke_width=4` to `6`), generous spacing (`buff=0.4+`) inside x in [-5.5, 5.5], y in [-3.1, 3.1] so text and shapes never overlap.
        6. Target 6 to 10 seconds total duration with smooth transitions (`ShowCreation` / `Create`, `Write`, `Transform`, `ReplacementTransform`, `FadeIn`, `Indicate`, `Rotate`) and end with `self.wait(0.8)`.
        """
}
