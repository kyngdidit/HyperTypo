// Engine.swift — логика переключателя: буфер нажатий, автоисправление, горячие клавиши.
// Перенесено из версии для Hammerspoon (init.lua 1.2.2). Места исправлений безопасности — [SECURITY].

import AppKit
import HyperTypoCore

/// Модификаторы в фиксированном порядке ⌃⌥⇧⌘
struct Mods: Equatable {
    var ctrl = false, alt = false, shift = false, cmd = false, fn = false
    init(ctrl: Bool = false, alt: Bool = false, shift: Bool = false, cmd: Bool = false, fn: Bool = false) {
        self.ctrl = ctrl; self.alt = alt; self.shift = shift; self.cmd = cmd; self.fn = fn
    }
    init(_ f: CGEventFlags) {
        ctrl = f.contains(.maskControl); alt = f.contains(.maskAlternate)
        shift = f.contains(.maskShift); cmd = f.contains(.maskCommand); fn = f.contains(.maskSecondaryFn)
    }
    var cgFlags: CGEventFlags {
        var f: CGEventFlags = []
        if ctrl { f.insert(.maskControl) }; if alt { f.insert(.maskAlternate) }
        if shift { f.insert(.maskShift) }; if cmd { f.insert(.maskCommand) }
        if fn { f.insert(.maskSecondaryFn) }
        return f
    }
    /// имена без fn — для горячих клавиш
    var names: [String] {
        var n: [String] = []
        if ctrl { n.append("ctrl") }; if alt { n.append("alt") }
        if shift { n.append("shift") }; if cmd { n.append("cmd") }
        return n
    }
    var count: Int { names.count }
}

struct Hotkey: Equatable {
    var mods: [String]     // подмножество ["ctrl","alt","shift","cmd"] в этом порядке
    var code: Int
}

final class Engine {
    // ------------------------------------------------------------ константы
    static let modOrder = ["ctrl", "alt", "shift", "cmd"]
    static let modSym = ["ctrl": "⌃", "alt": "⌥", "shift": "⇧", "cmd": "⌘"]
    static let tapKeys: [String: [Int]] = ["shift": [56, 60], "alt": [58, 61], "ctrl": [59, 62], "cmd": [55, 54]]
    static let tapNames = ["shift": "Shift (⇧)", "alt": "Option (⌥)", "ctrl": "Control (⌃)", "cmd": "Command (⌘)"]
    static let fKeys: [Int: String] = [122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
        100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
        106: "F16", 64: "F17", 79: "F18", 80: "F19"]
    static let hkLabel = ["word": "Перевести последнее слово", "selection": "Перевести выделенное"]
    private static let resetKeys: Set<Int> = [36, 76, 48, 53, 117, 115, 119, 116, 121, 123, 124, 125, 126]
    // ⌘ + C V X Z A S Q W H M N T O P F R , `
    private static let cmdReserved: Set<Int> = [8, 9, 7, 6, 0, 1, 12, 13, 4, 46, 45, 17, 31, 35, 3, 15, 43, 50]
    private let maxBuf = 300
    private let maxWord = 64             // [SECURITY] максимум символов, стираемых без проверки
    private let maxSelection = 10_000    // [SECURITY] лимит на объём выделения
    private let maxExceptions = 5_000
    private let jobTimeout = 1.5         // [SECURITY] аварийный сброс зависшего исправления
    private let hidState: Int64 = 1      // kCGEventSourceStateHIDSystemState

    // ------------------------------------------------------------ настройки
    let defaults = UserDefaults.standard
    let detector = Detector()
    var autoCorrect = true { didSet { defaults.set(autoCorrect, forKey: "autoCorrect") } }
    var idleReset: TimeInterval = 10
    var verifyText = true
    var hardwareOnly = true
    var excludedApps = Set<String>()
    /// [SECURITY] здесь нажатия не запоминаются вообще: терминалы (пароли sudo/ssh), менеджеры паролей
    var privateApps: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "net.kovidgoyal.kitty", "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable", "org.alacritty", "com.github.wez.wezterm",
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "org.keepassxc.keepassxc", "com.apple.keychainaccess", "com.apple.Passwords",
        "com.lastpass.LastPass", "com.dashlane.dashlanephonefinal",
    ]
    private(set) var layouts: [Lang: String] = [:]
    private(set) var hkWord: Hotkey? = Hotkey(mods: ["ctrl", "alt"], code: KEY_SPACE)
    private(set) var hkSelection: Hotkey? = Hotkey(mods: ["ctrl", "alt", "shift"], code: KEY_SPACE)
    private(set) var doubleTap: String? = "shift"

    /// показать уведомление (подключает AppDelegate)
    var notify: (String, Double) -> Int = { _, _ in 0 }
    var closeNotice: (Int) -> Void = { _ in }

    // ------------------------------------------------------------ состояние
    private var buf: [KeyStroke] = []
    private var busy = false
    private final class Job { let id: Int; var extraSpace = false; var interrupted = false
        var prevSource: String?; var notice: String?; init(id: Int) { self.id = id } }
    private var job: Job?
    private struct Queued { let code: Int; let mods: Mods; let ch: String }
    private var queue: [Queued] = []      // [SECURITY] нажатия, пришедшие во время исправления
    private var jobSeq = 0
    private struct LastAuto { let t: TimeInterval; let first: KeyStroke; let n: Int; let key: String; let lang: Lang }
    private var lastAuto: LastAuto?
    private var tapDownAt: TimeInterval?
    private var lastTap: TimeInterval = 0
    private var idleWork: DispatchWorkItem?
    var currentBundle = ""
    private struct Recording { let which: String; var notice: Int; var timer: DispatchWorkItem? }
    private var recording: Recording?

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
    private func log(_ reason: String) { NSLog("HyperTypo: %@", reason) }   // [SECURITY] без текста

    // ------------------------------------------------------------ запуск
    func setUp(resources: URL) {
        do { try detector.load(from: resources) }
        catch {
            log("словари не загружены")
            _ = notify("HyperTypo: словари не загружены, автоисправление выключено", 4)
        }
        loadState()
        loadHotkeys()
        detectLayouts()
        currentBundle = MacSystem.frontBundleID()
    }

    /// [SECURITY] значения из настроек проверяются по типу и содержимому
    private func loadState() {
        if let a = defaults.object(forKey: "autoCorrect") as? Bool { autoCorrect = a }
        if let s = defaults.array(forKey: "exceptions") {
            var n = 0
            for case let w as String in s where n < maxExceptions {
                if Detector.isPlainWord(w, .en) || Detector.isPlainWord(w, .ru) { detector.exceptions.insert(w); n += 1 }
            }
        }
        if let ex = defaults.dictionary(forKey: "excluded") {
            for (id, v) in ex where id.count < 256 { if let b = v as? Bool, b { excludedApps.insert(id) } }
        }
        if let v = defaults.object(forKey: "idleReset") as? Double, v >= 0, v <= 3600 { idleReset = v }
        if let v = defaults.object(forKey: "verifyText") as? Bool { verifyText = v }
        if let v = defaults.object(forKey: "hardwareOnly") as? Bool { hardwareOnly = v }
    }

    private func saveExceptions() {
        defaults.set(detector.exceptions.sorted(), forKey: "exceptions")
    }

    func setExcluded(_ bundle: String, _ on: Bool) {
        guard !bundle.isEmpty else { return }
        if on { excludedApps.insert(bundle) } else { excludedApps.remove(bundle) }
        var d = defaults.dictionary(forKey: "excluded") ?? [:]
        d[bundle] = on
        defaults.set(d, forKey: "excluded")
    }

    func removeException(_ w: String) { detector.exceptions.remove(w); saveExceptions() }

    func detectLayouts() {
        let ids = MacSystem.enabledLayoutIDs()
        if let ru = defaults.string(forKey: "layoutRU") { layouts[.ru] = ru }
        else {
            layouts[.ru] = ids.last(where: { $0.contains("RussianWin") }) ?? ids.first(where: { $0.contains("Russian") })
        }
        if let en = defaults.string(forKey: "layoutEN") { layouts[.en] = en }
        else {
            // Dvorak/Colemak не подбираем: таблицы клавиш рассчитаны на QWERTY
            let pref = ["\\.ABC$", "\\.US$", "\\.British$", "\\.ABC-", "\\.US", "\\.British", "Australian", "Canadian", "Irish"]
            layouts[.en] = nil
            outer: for p in pref {
                for id in ids where !id.contains("Russian") && id.range(of: p, options: .regularExpression) != nil {
                    layouts[.en] = id; break outer
                }
            }
        }
        if layouts[.en] == nil || layouts[.ru] == nil {
            _ = notify("HyperTypo: не нашёл английскую и русскую раскладки.\nДобавьте их в Настройки → Клавиатура → Источники ввода.", 6)
        }
    }

    private func curLang() -> Lang? {
        guard let id = MacSystem.currentSourceID() else { return nil }
        if id == layouts[.en] { return .en }
        if id == layouts[.ru] { return .ru }
        return nil
    }

    // ------------------------------------------------------------ буфер
    func reset() {
        buf.removeAll(); lastAuto = nil
        idleWork?.cancel(); idleWork = nil
    }

    private func touchIdle() {
        idleWork?.cancel()
        guard idleReset > 0 else { return }
        let w = DispatchWorkItem { [weak self] in self?.reset() }
        idleWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + idleReset, execute: w)
    }

    private func typedOf(_ seg: [KeyStroke]) -> String { seg.map { $0.ch }.joined() }
    private func textOf(_ seg: [KeyStroke], _ lang: Lang) -> String {
        seg.map { Detector.char($0.code, $0.shift, lang) ?? "" }.joined()
    }

    /// последнее слово вместе с пробелами после него
    private func lastWordSegment() -> [KeyStroke] {
        var i = buf.count - 1
        while i >= 0 && buf[i].code == KEY_SPACE { i -= 1 }
        while i >= 0 && buf[i].code != KEY_SPACE { i -= 1 }
        return Array(buf[(i + 1)...])
    }

    // ------------------------------------------------------------ исправление
    private func newJob(extraSpace: Bool = false) -> Job {
        jobSeq += 1
        let j = Job(id: jobSeq)
        j.extraSpace = extraSpace
        job = j; busy = true
        let id = j.id
        DispatchQueue.main.asyncAfter(deadline: .now() + jobTimeout) { [weak self] in
            if let s = self, let cur = s.job, cur.id == id { s.abortJob("timeout") }
        }
        return j
    }

    private func finishJob() { job = nil; busy = false; drain() }

    private func abortJob(_ reason: String) {
        guard let j = job else { return }
        job = nil
        log("исправление отменено: \(reason)")
        if let prev = j.prevSource { MacSystem.selectSource(prev) }
        if j.extraSpace { MacSystem.postKey(KEY_SPACE) }        // вернуть «проглоченный» пробел
        reset()
        busy = false
        if let n = j.notice { _ = notify("HyperTypo: " + n, 1.5) }
        drain()
    }

    /// [SECURITY] нажатия из очереди проигрываются по порядку, символ — уже в новой раскладке
    private func drain() {
        while !busy && !queue.isEmpty {
            let p = queue.removeFirst()
            var ch = p.ch
            if let cur = curLang(), !(p.mods.cmd || p.mods.ctrl || p.mods.alt),
               let c = Detector.char(p.code, p.mods.shift, cur) { ch = c }
            if !feed(code: p.code, mods: p.mods, ch: ch) { MacSystem.postKey(p.code, flags: p.mods.cgFlags) }
        }
    }

    /// Стереть seg, переключить раскладку, перенабрать те же клавиши.
    /// [SECURITY] Порядок: проверить текст → переключить раскладку → убедиться → стереть и набрать одним блоком.
    private func startRetype(_ seg: [KeyStroke], target: Lang, extraSpace: Bool, maxUnverified: Int,
                             onSuccess: (() -> Void)? = nil) {
        let j = newJob(extraSpace: extraSpace)
        DispatchQueue.main.async { [self] in
            guard job === j else { return }
            if MacSystem.secureInput() { return abortJob("secure input") }
            let v: MacSystem.Verify = verifyText ? MacSystem.verifyBeforeCaret(typedOf(seg)) : .unknown
            switch v {
            case .secure: return abortJob("secure field")
            case .mismatch: return abortJob("text mismatch")
            case .unknown where seg.count > maxUnverified:
                j.notice = "не могу проверить текст в этом приложении — выделите его и нажмите \(formatHotkey(hkSelection))"
                return abortJob("unverifiable")
            default: break
            }
            guard let targetId = layouts[target] else { return abortJob("no layout") }
            j.prevSource = MacSystem.currentSourceID()
            MacSystem.selectSource(targetId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [self] in
                guard job === j else { return }
                if j.interrupted { return abortJob("interrupted") }
                if MacSystem.currentSourceID() != targetId { return abortJob("layout not switched") }
                if MacSystem.secureInput() { return abortJob("secure input") }
                for _ in seg { MacSystem.postKey(KEY_BACKSPACE) }
                for e in seg { MacSystem.postKey(e.code, flags: e.shift ? .maskShift : []) }
                if j.extraSpace { MacSystem.postKey(KEY_SPACE) }
                for e in seg { e.ch = Detector.char(e.code, e.shift, target) ?? e.ch }
                onSuccess?()
                finishJob()
            }
        }
    }

    // ------------------------------------------------------------ действия
    func convertLastWord() {
        guard !busy, let cur = curLang() else { return }   // не наша раскладка (IME и т.п.) — ничего
        let seg = lastWordSegment()
        guard !seg.isEmpty else { return }
        var learn: LastAuto? = nil
        if let la = lastAuto, now() - la.t < 15 {
            let nWord = seg.filter { $0.code != KEY_SPACE }.count
            if seg[0] === la.first && nWord == la.n { learn = la }
            lastAuto = nil
        }
        startRetype(seg, target: cur.other, extraSpace: false, maxUnverified: maxWord) { [self] in
            if let l = learn {                    // откат автоисправления → исключение
                detector.exceptions.insert(l.key)
                // [SECURITY] на диск — только слова из букв; похожее на пароль/код живёт до перезапуска
                if Detector.isPlainWord(l.key, l.lang) { saveExceptions() }
                _ = notify("HyperTypo: слово больше не исправляю", 1.5)
            }
        }
    }

    func convertSelection() {
        guard !busy else { return }
        let j = newJob()
        DispatchQueue.main.async { [self] in
            guard job === j else { return }
            if MacSystem.secureInput() { return abortJob("secure input") }
            switch MacSystem.selectedTextViaAX() {
            case .secure: return abortJob("secure field")
            case .text(let s): pasteConverted(s, job: j)
            case .empty where !buf.isEmpty:
                // [BUG] AX сообщил «ничего не выделено» — не трогаем ⌘C (в редакторах копирует всю строку)
                convertPhrase()
            default:
                copySelectionAsync(job: j) { [self] text in
                    guard job === j else { return }
                    if let t = text, !t.isEmpty { pasteConverted(t, job: j) } else { convertPhrase() }
                }
            }
        }
    }

    /// ничего не выделено — вся набранная фраза. [SECURITY] Только после проверки текста.
    private func convertPhrase() {
        guard let cur = curLang(), !buf.isEmpty else { return finishJob() }
        let seg = buf
        job = nil; busy = false
        startRetype(seg, target: cur.other, extraSpace: false, maxUnverified: 0)
    }

    /// Запасной путь: ⌘C и ожидание буфера обмена БЕЗ блокировки главного потока.
    /// [BUG] В Lua-версии ожидание блокировало поток, и наш же перехватчик задерживал ⌘C.
    private func copySelectionAsync(job j: Job, completion: @escaping (String?) -> Void) {
        let saved = MacSystem.savePasteboard()
        let cc = MacSystem.pasteboardChangeCount
        MacSystem.postKey(KEY_C, flags: .maskCommand)
        var tries = 0
        func poll() {
            tries += 1
            if MacSystem.pasteboardChangeCount != cc {
                let s = MacSystem.pasteboardString()
                // [SECURITY] восстанавливаем, только если после нашего ⌘C больше никто не писал
                if MacSystem.pasteboardChangeCount == cc + 1 { MacSystem.restorePasteboard(saved) }
                completion(s)
            } else if tries >= 18 {
                completion(nil)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: poll)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: poll)
    }

    private func pasteConverted(_ txt: String, job j: Job) {
        guard txt.utf16.count <= maxSelection else {                // [SECURITY] валидация ввода
            j.notice = "выделение слишком большое"
            return abortJob("bad selection")
        }
        let (out, target) = Detector.convertText(txt)
        let saved = MacSystem.savePasteboard()
        MacSystem.writeTransient(out)
        let ours = MacSystem.pasteboardChangeCount
        MacSystem.postKey(KEY_V, flags: .maskCommand)
        if let id = layouts[target] { MacSystem.selectSource(id) }
        reset()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            // [SECURITY] не затираем то, что пользователь успел скопировать сам
            if MacSystem.pasteboardChangeCount == ours { MacSystem.restorePasteboard(saved) }
        }
        finishJob()
    }

    // ------------------------------------------------------------ горячие клавиши
    static func keyName(_ code: Int) -> String {
        if let f = fKeys[code] { return f }
        if code == KEY_SPACE { return "Space" }
        if let k = Detector.keys[code] { return k[0].uppercased() }
        return "клавиша \(code)"
    }

    func formatHotkey(_ hk: Hotkey?) -> String {
        guard let hk = hk else { return "выкл." }
        return hk.mods.compactMap { Engine.modSym[$0] }.joined() + Engine.keyName(hk.code)
    }

    private static func normalizeMods(_ list: [String]) -> [String] {
        let set = Set(list)
        return modOrder.filter { set.contains($0) }
    }

    /// из настроек: .some(nil) — выключено, nil — неверное значение
    private static func parseHotkey(_ v: Any?) -> Hotkey?? {
        if let s = v as? String, s == "off" { return .some(nil) }
        guard let d = v as? [String: Any], let codeNum = d["code"] as? NSNumber else { return nil }
        let code = codeNum.intValue
        guard Double(code) == codeNum.doubleValue, (0...127).contains(code) else { return nil }
        let mods = (d["mods"] as? [Any])?.compactMap { $0 as? String } ?? []
        return .some(Hotkey(mods: normalizeMods(mods), code: code))
    }

    /// [SECURITY] нельзя назначить то, что сломает набор или перехватит системные команды
    func checkHotkey(_ hk: Hotkey, which: String) -> (Bool, String?) {
        let m = Set(hk.mods), code = hk.code
        let isF = Engine.fKeys[code] != nil
        if !isF && Detector.keys[code] == nil {
            return (false, "можно использовать букву, цифру, знак, пробел или F1–F19")
        }
        if !isF && !(m.contains("cmd") || m.contains("ctrl") || m.contains("alt")) {
            return (false, "добавьте ⌃, ⌥ или ⌘ — иначе сочетание будет мешать обычному набору")
        }
        if m.contains("cmd") && !m.contains("ctrl") && !m.contains("alt") {
            if Engine.cmdReserved.contains(code) || code == KEY_SPACE || (m.contains("shift") && [20, 21, 23].contains(code)) {
                return (false, "это сочетание занято системой или приложениями")
            }
        }
        let other = which == "word" ? hkSelection : hkWord
        if let o = other, o == hk { return (false, "это сочетание уже назначено на другое действие") }
        if code == KEY_SPACE && m.contains("ctrl") && !m.contains("cmd") && !m.contains("shift") {
            return (true, "macOS может использовать его для смены раскладки — тогда оно не сработает")
        }
        return (true, nil)
    }

    private func saveHotkeys() {
        func ser(_ hk: Hotkey?) -> Any {
            if let h = hk { return ["mods": h.mods, "code": h.code] as [String: Any] }
            return "off"
        }
        let d: [String: Any] = ["word": ser(hkWord), "selection": ser(hkSelection), "doubleTap": doubleTap ?? "off"]
        defaults.set(d, forKey: "hotkeys")
    }

    /// [SECURITY] сохранённое проверяется: plist могли изменить
    private func loadHotkeys() {
        guard let s = defaults.dictionary(forKey: "hotkeys") else { return }
        for which in ["word", "selection"] {
            guard let parsed = Engine.parseHotkey(s[which]) else { continue }
            if let hk = parsed {
                if checkHotkey(hk, which: which).0 { if which == "word" { hkWord = hk } else { hkSelection = hk } }
            } else {
                if which == "word" { hkWord = nil } else { hkSelection = nil }
            }
        }
        if let dt = s["doubleTap"] as? String {
            if dt == "off" { doubleTap = nil } else if Engine.tapKeys[dt] != nil { doubleTap = dt }
        }
    }

    var hotkeyWord: Hotkey? { hkWord }
    var hotkeySelection: Hotkey? { hkSelection }
    var doubleTapKey: String? { doubleTap }

    func setDoubleTap(_ mod: String?) {
        if let m = mod, Engine.tapKeys[m] == nil { return }
        doubleTap = mod; saveHotkeys()
    }

    func resetHotkeys() {
        defaults.removeObject(forKey: "hotkeys")
        hkWord = Hotkey(mods: ["ctrl", "alt"], code: KEY_SPACE)
        hkSelection = Hotkey(mods: ["ctrl", "alt", "shift"], code: KEY_SPACE)
        doubleTap = "shift"
        _ = notify("Горячие клавиши сброшены", 1.5)
    }

    private func stopRecording(_ msg: String? = nil) {
        guard let r = recording else { return }
        recording = nil
        r.timer?.cancel()
        closeNotice(r.notice)
        if let m = msg { _ = notify(m, 2) }
    }

    private func armRecordingTimer() {
        recording?.timer?.cancel()
        // [SECURITY] запись не может «повиснуть» и поглощать клавиатуру: 10 секунд
        let w = DispatchWorkItem { [weak self] in self?.stopRecording("Время вышло, сочетание не изменено") }
        recording?.timer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: w)
    }

    func recordHotkey(_ which: String) {
        guard let label = Engine.hkLabel[which], !busy else { return }
        stopRecording()
        let n = notify("Нажмите новое сочетание для «\(label)»\nEsc — отмена, Delete — выключить", 10)
        recording = Recording(which: which, notice: n, timer: nil)
        armRecordingTimer()
    }

    private func handleRecordKey(code: Int, mods: Mods) {
        guard let r = recording, let label = Engine.hkLabel[r.which] else { return }
        let names = mods.names
        if code == KEY_ESC && names.isEmpty { return stopRecording("Отменено") }
        if code == KEY_BACKSPACE && names.isEmpty {
            if r.which == "word" { hkWord = nil } else { hkSelection = nil }
            saveHotkeys()
            return stopRecording("«\(label)»: сочетание выключено")
        }
        let hk = Hotkey(mods: names, code: code)
        let (ok, msg) = checkHotkey(hk, which: r.which)
        if !ok {
            _ = notify("Нельзя: \(msg ?? "").\nНажмите другое сочетание или Esc.", 3)
            armRecordingTimer()
            return
        }
        if r.which == "word" { hkWord = hk } else { hkSelection = hk }
        saveHotkeys()
        stopRecording("«\(label)»: \(formatHotkey(hk))" + (msg.map { "\nВнимание: " + $0 } ?? ""))
    }

    private func isHotkey(_ hk: Hotkey?, _ code: Int, _ mods: Mods) -> Bool {
        guard let hk = hk, hk.code == code else { return false }
        return mods.names == hk.mods
    }

    // ------------------------------------------------------------ обработка нажатий
    /// true — поглотить нажатие
    private func feed(code: Int, mods: Mods, ch: String) -> Bool {
        if isHotkey(hkWord, code, mods) { convertLastWord(); return true }
        if isHotkey(hkSelection, code, mods) { convertSelection(); return true }

        // [SECURITY] в «приватных» приложениях и при защищённом вводе ничего не запоминаем
        if privateApps.contains(currentBundle) || MacSystem.secureInput() { reset(); return false }
        if mods.cmd || mods.ctrl || mods.alt { reset(); return false }
        if code == KEY_BACKSPACE { if !buf.isEmpty { buf.removeLast() }; return false }
        if Engine.resetKeys.contains(code) || Detector.keys[code] == nil || ch.isEmpty { reset(); return false }

        if code == KEY_SPACE && autoCorrect && !excludedApps.contains(currentBundle) {
            var seg: [KeyStroke] = []
            var i = buf.count - 1
            while i >= 0 && buf[i].code != KEY_SPACE { seg.insert(buf[i], at: 0); i -= 1 }
            if !seg.isEmpty, let cur = curLang(), let target = detector.decide(seg, cur: cur) {
                let key = seg.map { Detector.char($0.code, false, cur) ?? "" }.joined()
                startRetype(seg, target: target, extraSpace: true, maxUnverified: maxWord) { [self] in
                    buf.append(KeyStroke(code: KEY_SPACE, shift: false, ch: " "))
                    lastAuto = LastAuto(t: now(), first: seg[0], n: seg.count, key: key, lang: cur)
                }
                return true
            }
        }
        buf.append(KeyStroke(code: code, shift: mods.shift, ch: ch))
        if buf.count > maxBuf { buf.removeFirst() }
        return false
    }

    private func onFlags(code: Int, mods: Mods) {
        guard let mod = doubleTap, !busy, recording == nil, let keys = Engine.tapKeys[mod] else { return }
        if keys.contains(code) {
            let active: Bool
            switch mod {
            case "shift": active = mods.shift
            case "alt": active = mods.alt
            case "ctrl": active = mods.ctrl
            default: active = mods.cmd
            }
            if active && mods.count == 1 {
                tapDownAt = now()
            } else if let down = tapDownAt, !active {
                let t = now()
                if t - down < 0.3 {
                    if t - lastTap < 0.45 { lastTap = 0; convertLastWord() } else { lastTap = t }
                }
                tapDownAt = nil
            }
        } else {
            tapDownAt = nil; lastTap = 0
        }
    }

    /// Вызывается из перехватчика. true — поглотить событие.
    func handle(type: CGEventType, event: CGEvent) -> Bool {
        if event.getIntegerValueField(.eventSourceUserData) == MAGIC { return false }

        if type == .leftMouseDown || type == .rightMouseDown {
            job?.interrupted = true               // [SECURITY] клик во время исправления — отмена
            reset(); lastTap = 0
            return false
        }
        // [SECURITY] синтетический ввод других программ не записываем и не исправляем
        if hardwareOnly && event.getIntegerValueField(.eventSourceStateID) != hidState {
            if type == .keyDown && !busy { reset() }
            return false
        }
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let mods = Mods(event.flags)
        if type == .flagsChanged { onFlags(code: code, mods: mods); return false }
        guard type == .keyDown else { return false }

        touchIdle()
        tapDownAt = nil; lastTap = 0
        if recording != nil { handleRecordKey(code: code, mods: mods); return true }

        var len = 0
        var chars = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &len, unicodeString: &chars)
        let ch = String(utf16CodeUnits: chars, count: max(0, min(len, 4)))

        if busy {
            // [SECURITY] не даём нажатиям вклиниться между нашим стиранием и перенабором
            if queue.count < 200 { queue.append(Queued(code: code, mods: mods, ch: ch)) }
            return true
        }
        return feed(code: code, mods: mods, ch: ch)
    }

    func appActivated(_ bundle: String) {
        currentBundle = bundle
        job?.interrupted = true
        reset()
    }

    /// перехват остановлен (нет доступа и т.п.) — сбросить всё, нажатия из очереди не терять
    func halt() {
        stopRecording()
        job = nil; busy = false
        let q = queue; queue.removeAll()
        for p in q { MacSystem.postKey(p.code, flags: p.mods.cgFlags) }
        reset()
    }
}
