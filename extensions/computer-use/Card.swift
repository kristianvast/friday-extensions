import AppKit
import SwiftUI

@MainActor
enum Card {
    private static var panel: NSPanel?

    nonisolated static func ask(_ goal: String) -> Bool {
        final class Answer: @unchecked Sendable { var yes = false }
        let answer = Answer()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            show(CardView(title: "Want me to do it?", detail: goal) { yes in
                guard panel?.isVisible == true else { return }
                hide()
                answer.yes = yes
                done.signal()
            }, clickable: true)
        }
        let answered = done.wait(timeout: .now() + 60) == .success
        if !answered { DispatchQueue.main.async { hide() } }
        return answered && answer.yes
    }

    static func driving(_ goal: String) {
        show(CardView(title: "Friday is driving. Esc stops me.", detail: goal, answer: nil), clickable: false)
    }

    static func hide() {
        panel?.orderOut(nil)
    }

    private static func show(_ view: CardView, clickable: Bool) {
        let panel = panel ?? {
            let made = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            made.isOpaque = false
            made.backgroundColor = .clear
            made.hasShadow = true
            made.hidesOnDeactivate = false
            made.level = .statusBar
            made.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            self.panel = made
            return made
        }()
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        panel.contentView = host
        panel.ignoresMouseEvents = !clickable
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        panel.setFrame(CGRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height - 56, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
    }
}

private struct CardView: View {
    let title: String
    let detail: String
    let answer: ((Bool) -> Void)?
    private let mint = Color(red: 0.36, green: 0.86, blue: 0.69)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            Text(detail).font(.system(size: 13)).foregroundStyle(.white.opacity(0.75)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if let answer {
                HStack(spacing: 8) {
                    Button("Let Friday drive") { answer(true) }
                        .buttonStyle(.plain).padding(.horizontal, 14).padding(.vertical, 7)
                        .background(Capsule().fill(mint)).foregroundStyle(.black)
                    Button("I’ll do it") { answer(false) }
                        .buttonStyle(.plain).padding(.horizontal, 14).padding(.vertical, 7)
                        .background(Capsule().fill(Color.white.opacity(0.14))).foregroundStyle(.white)
                }
                .font(.system(size: 13, weight: .medium))
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(red: 0.03, green: 0.04, blue: 0.07).opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(mint.opacity(0.35), lineWidth: 1))
        .shadow(color: mint.opacity(0.25), radius: 14)
    }
}
