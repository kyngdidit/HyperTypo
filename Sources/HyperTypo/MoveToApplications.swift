// MoveToApplications.swift — предложить переместить приложение в «Программы».
//
// Зачем: если запустить HyperTypo прямо из образа диска или из «Загрузок», macOS запускает его
// из временного места (App Translocation), и выданный «Универсальный доступ» может «потеряться».

import AppKit

@MainActor
enum MoveToApplications {
    private static let skipKey = "skipMoveToApplications"

    /// true — приложение перемещено и сейчас будет перезапущено (продолжать запуск не нужно)
    static func offerIfNeeded() -> Bool {
        let path = Bundle.main.bundlePath
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/") { return false }
        if UserDefaults.standard.bool(forKey: skipKey) { return false }
        guard path.hasSuffix(".app") else { return false }     // запуск из сборки разработчика — не трогаем

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Переместить HyperTypo в «Программы»?"
        alert.informativeText = "Так macOS запомнит выданный доступ, а программа будет запускаться при входе в систему."
        alert.addButton(withTitle: "Переместить")
        alert.addButton(withTitle: "Не сейчас")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Больше не спрашивать"
        let answer = alert.runModal()
        if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: skipKey) }
        guard answer == .alertFirstButtonReturn else { return false }

        let dest = URL(fileURLWithPath: "/Applications/HyperTypo.app")
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: dest.path) {
                // старую версию — в Корзину, а не безвозвратно
                try fm.trashItem(at: dest, resultingItemURL: nil)
            }
            try fm.copyItem(at: URL(fileURLWithPath: path), to: dest)
        } catch {
            let e = NSAlert()
            e.messageText = "Не получилось переместить HyperTypo"
            e.informativeText = "Перетащите его в папку «Программы» вручную. (\(error.localizedDescription))"
            e.runModal()
            return false
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: dest, configuration: cfg) { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        }
        return true
    }
}
