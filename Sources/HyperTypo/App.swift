// App.swift — точка входа: значок в строке меню, меню, запуск перехвата, первый запуск.

import AppKit
import ServiceManagement
import HyperTypoCore

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)      // без значка в Dock
        app.run()
    }

    private let engine = Engine()
    private let hud = HUD()
    private var tap: EventTap!
    private var statusItem: NSStatusItem!
    private lazy var onboarding = Onboarding { [weak self] in self?.accessGranted() }
    private var actions: [MenuAction] = []

    // ------------------------------------------------------------ запуск
    func applicationDidFinishLaunching(_ notification: Notification) {
        if MoveToApplications.offerIfNeeded() { return }    // перемещаемся и перезапускаемся

        engine.notify = { [weak self] text, secs in
            MainActor.assumeIsolated { self?.hud.show(text, seconds: secs) ?? 0 }
        }
        engine.closeNotice = { [weak self] id in
            MainActor.assumeIsolated { self?.hud.close(id) }
        }
        if let res = Bundle.main.resourceURL { engine.setUp(resources: res) }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        tap = EventTap(engine: engine)
        tap.onAccessLost = { [weak self] in
            MainActor.assumeIsolated {
                self?.updateTitle()
                self?.onboarding.show()
            }
        }
        if tap.start() {
            hud.show("HyperTypo работает", seconds: 1.5)
        } else {
            onboarding.show()
        }
        tap.startWatchdog()
        updateTitle()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let id = app?.bundleIdentifier ?? ""
            MainActor.assumeIsolated { self?.engine.appActivated(id) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        tap?.stop()
    }

    private func accessGranted() {
        if tap.start() {
            hud.show("Готово! HyperTypo работает.\nЗначок с двумя кругами — в строке меню.", seconds: 3)
        }
        updateTitle()
    }

    /// Шаблонные иконки строки меню: macOS сама красит их под светлую/тёмную тему
    private static func menuBarImage(_ name: String) -> NSImage? {
        guard let img = NSImage(named: name) else { return nil }
        img.isTemplate = true
        img.size = NSSize(width: 22, height: 18)
        return img
    }
    private lazy var iconNormal = AppDelegate.menuBarImage("MenuBarIcon")
    private lazy var iconAlert = AppDelegate.menuBarImage("MenuBarIconAlert")

    private func updateTitle() {
        guard let button = statusItem?.button else { return }
        let running = tap?.isRunning ?? false
        if let normal = iconNormal, let alert = iconAlert {
            button.image = running ? normal : alert
            button.title = ""
        } else {
            // запасной вариант, если картинок нет в сборке
            button.image = nil
            button.title = !running ? "Aa⚠︎" : (engine.autoCorrect ? "Aa⇄" : "Aa")
        }
        // автоисправление выключено — иконка бледнее (штатное поведение строки меню)
        button.appearsDisabled = running && !engine.autoCorrect
        button.toolTip = !running ? "HyperTypo: нет «Универсального доступа»"
            : "HyperTypo — автоисправление " + (engine.autoCorrect ? "включено" : "выключено")
    }

    // ------------------------------------------------------------ меню
    /// Меню собирается заново при каждом открытии — так оно всегда актуально.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        actions.removeAll()
        let running = tap?.isRunning ?? false

        if !running {
            add(menu, "Нужен «Универсальный доступ»…") { [weak self] in self?.onboarding.show() }
            menu.addItem(.separator())
        }

        add(menu, "Автоисправление", checked: engine.autoCorrect) { [weak self] in
            guard let s = self else { return }
            s.engine.autoCorrect.toggle()
            s.updateTitle()
        }
        let front = NSWorkspace.shared.frontmostApplication
        let bid = front?.bundleIdentifier ?? ""
        let excluded = engine.excludedApps.contains(bid)
        let appItem = add(menu, "Не исправлять в «\(front?.localizedName ?? bid)»", checked: excluded) { [weak self] in
            self?.engine.setExcluded(bid, !excluded)
        }
        appItem.isEnabled = !bid.isEmpty && bid != Bundle.main.bundleIdentifier
        menu.addItem(.separator())

        let hk = NSMenuItem(title: "Горячие клавиши", action: nil, keyEquivalent: "")
        hk.submenu = hotkeyMenu()
        menu.addItem(hk)

        let exc = engine.detector.exceptions.sorted()
        let excItem = NSMenuItem(title: "Исключения (\(exc.count))", action: nil, keyEquivalent: "")
        let excMenu = NSMenu()
        if exc.isEmpty {
            let e = NSMenuItem(title: "пусто", action: nil, keyEquivalent: ""); e.isEnabled = false
            excMenu.addItem(e)
        }
        for w in exc {
            add(excMenu, "\(w)  ✕") { [weak self] in self?.engine.removeException(w) }
        }
        excItem.submenu = excMenu
        menu.addItem(excItem)

        let lay = NSMenuItem(title: "Раскладки: \(engine.layouts[.en] ?? "—") / \(engine.layouts[.ru] ?? "—")",
                             action: nil, keyEquivalent: "")
        lay.isEnabled = false
        menu.addItem(lay)
        menu.addItem(.separator())

        add(menu, "Запускать при входе в систему", checked: SMAppService.mainApp.status == .enabled) { [weak self] in
            self?.toggleLoginItem()
        }
        add(menu, "О программе HyperTypo") { [weak self] in self?.showAbout() }
        menu.addItem(.separator())
        add(menu, "Выйти") { NSApp.terminate(nil) }
    }

    private func hotkeyMenu() -> NSMenu {
        let m = NSMenu()
        add(m, "Перевести слово: \(engine.formatHotkey(engine.hotkeyWord)) — изменить…") { [weak self] in
            self?.engine.recordHotkey("word")
        }
        add(m, "Перевести выделенное: \(engine.formatHotkey(engine.hotkeySelection)) — изменить…") { [weak self] in
            self?.engine.recordHotkey("selection")
        }
        m.addItem(.separator())
        let head = NSMenuItem(title: "Двойное нажатие — перевести слово:", action: nil, keyEquivalent: "")
        head.isEnabled = false
        m.addItem(head)
        let dt = engine.doubleTapKey
        for mod in ["shift", "alt", "ctrl", "cmd"] {
            add(m, "    " + (Engine.tapNames[mod] ?? mod), checked: dt == mod) { [weak self] in
                self?.engine.setDoubleTap(mod)
            }
        }
        add(m, "    Выключено", checked: dt == nil) { [weak self] in self?.engine.setDoubleTap(nil) }
        m.addItem(.separator())
        add(m, "Сбросить по умолчанию") { [weak self] in self?.engine.resetHotkeys() }
        return m
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, checked: Bool = false, _ fn: @escaping () -> Void) -> NSMenuItem {
        let a = MenuAction(fn)
        actions.append(a)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
        item.target = a
        item.state = checked ? .on : .off
        menu.addItem(item)
        return item
    }

    // ------------------------------------------------------------ прочее
    private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            hud.show("Не получилось изменить автозапуск.\nПереместите HyperTypo в «Программы».", seconds: 3)
        }
    }

    private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let alert = NSAlert()
        alert.messageText = "HyperTypo \(v)"
        alert.informativeText = """
            Исправляет слова, набранные не в той раскладке (русская ↔ английская).

            Не отправляет данные в интернет и не сохраняет набранный текст.
            Открытый код: github.com/kyngdidit/HyperTypo
            Словари: wordfreq (CC BY-SA 4.0).
            """
        alert.runModal()
    }
}

/// Пункт меню с замыканием вместо селектора
final class MenuAction: NSObject {
    private let fn: () -> Void
    init(_ fn: @escaping () -> Void) { self.fn = fn }
    @objc func run() { fn() }
}
