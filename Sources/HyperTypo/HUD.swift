// HUD.swift — короткие всплывающие уведомления посреди экрана (как hs.alert в Hammerspoon).
// Окно не забирает фокус и не мешает набору.

import AppKit

@MainActor
final class HUD {
    private var panel: NSPanel?
    private var label: NSTextField?
    private var currentID = 0
    private var hideWork: DispatchWorkItem?

    /// Показать текст на `seconds` секунд. Возвращает id, по которому можно закрыть раньше.
    @discardableResult
    func show(_ text: String, seconds: Double) -> Int {
        currentID += 1
        let id = currentID
        let p = panel ?? makePanel()
        label?.stringValue = text
        layout(p)
        p.alphaValue = 1
        p.orderFrontRegardless()
        hideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.close(id) }
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
        return id
    }

    func close(_ id: Int) {
        guard id == currentID, let p = panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            p.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                if id == self.currentID { p.orderOut(nil) }
            }
        })
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 60),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]

        let bg = NSVisualEffectView()
        bg.material = .hudWindow
        bg.state = .active
        bg.blendingMode = .behindWindow
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 14
        bg.layer?.masksToBounds = true

        let l = NSTextField(wrappingLabelWithString: "")
        l.font = .systemFont(ofSize: 15, weight: .medium)
        l.alignment = .center
        l.textColor = .labelColor
        l.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(l)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 22),
            l.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -22),
            l.topAnchor.constraint(equalTo: bg.topAnchor, constant: 14),
            l.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -14),
        ])
        p.contentView = bg
        panel = p; label = l
        return p
    }

    private func layout(_ p: NSPanel) {
        guard let l = label, let screen = NSScreen.main else { return }
        l.preferredMaxLayoutWidth = 460
        let size = l.fittingSize
        let w = min(max(size.width + 44, 220), 504), h = size.height + 28
        let f = screen.visibleFrame
        p.setFrame(NSRect(x: f.midX - w / 2, y: f.minY + f.height * 0.25, width: w, height: h), display: true)
    }
}
