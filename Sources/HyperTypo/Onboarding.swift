// Onboarding.swift — окно первого запуска: зачем нужен «Универсальный доступ» и как его выдать.
// Как только доступ появляется, окно закрывается само и программа начинает работать без перезапуска.

import AppKit

@MainActor
final class Onboarding: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var poll: Timer?
    private let onGranted: () -> Void

    init(onGranted: @escaping () -> Void) { self.onGranted = onGranted }

    func show() {
        if window == nil { window = makeWindow() }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        poll?.invalidate()
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    private func check() {
        guard MacSystem.accessibilityTrusted() else { return }
        poll?.invalidate(); poll = nil
        window?.close(); window = nil
        onGranted()
    }

    func windowWillClose(_ notification: Notification) {
        // окно закрыли крестиком — продолжаем ждать доступ в фоне, проверку не останавливаем
    }

    @objc private func openSettings() {
        // добавит HyperTypo в список «Универсального доступа» (выключенным) и покажет системный запрос
        _ = MacSystem.accessibilityTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func makeWindow() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 300),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "HyperTypo"
        w.isReleasedWhenClosed = false
        w.delegate = self

        let title = NSTextField(labelWithString: "HyperTypo нужен «Универсальный доступ»")
        title.font = .systemFont(ofSize: 17, weight: .semibold)

        let body = NSTextField(wrappingLabelWithString: """
            Чтобы исправлять слова, набранные не в той раскладке, HyperTypo должен видеть нажатия \
            клавиш и перенабирать слово. macOS разрешает это только с вашего согласия.

            1. Нажмите «Открыть настройки».
            2. Включите переключатель у HyperTypo (macOS попросит пароль или Touch ID).
            3. Вернитесь сюда — окно закроется само.

            HyperTypo ничего не отправляет в интернет и не сохраняет набранный текст. \
            Поля паролей macOS ему не показывает.
            """)
        body.font = .systemFont(ofSize: 13)
        body.preferredMaxLayoutWidth = 460

        let open = NSButton(title: "Открыть настройки", target: self, action: #selector(openSettings))
        open.bezelStyle = .rounded
        open.keyEquivalent = "\r"
        let quit = NSButton(title: "Выйти", target: self, action: #selector(quit))
        quit.bezelStyle = .rounded

        let buttons = NSStackView(views: [quit, open])
        buttons.orientation = .horizontal
        buttons.spacing = 12
        let stack = NSStackView(views: [title, body, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 28, bottom: 24, right: 28)
        stack.translatesAutoresizingMaskIntoConstraints = false
        buttons.setHuggingPriority(.defaultHigh, for: .horizontal)

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        w.contentView = content
        return w
    }
}
