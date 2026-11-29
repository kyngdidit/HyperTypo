// MacSystem.swift — всё, что обращается к macOS: нажатия, раскладки, Accessibility, буфер обмена.

import AppKit
import Carbon
import ApplicationServices
import HyperTypoCore

/// Метка наших синтетических событий, чтобы перехватчик их пропускал
let MAGIC: Int64 = 0x50554E54
let KEY_SPACE = 49, KEY_BACKSPACE = 51, KEY_ESC = 53, KEY_C = 8, KEY_V = 9

enum MacSystem {
    // [SECURITY] собственный «частный» источник событий: наши нажатия не выглядят
    // как пришедшие с физической клавиатуры
    private static let source = CGEventSource(stateID: .privateState)

    static func postKey(_ code: Int, flags: CGEventFlags = []) {
        for down in [true, false] {
            guard let ev = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down) else { continue }
            ev.flags = flags
            ev.setIntegerValueField(.eventSourceUserData, value: MAGIC)
            ev.post(tap: .cghidEventTap)
        }
    }

    // ------------------------------------------------------------ раскладки (TIS)
    private static func sourceID(_ src: TISInputSource) -> String? {
        guard let ptr = TISGetInputSourceProperty(src, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
    }

    static func currentSourceID() -> String? {
        guard let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return sourceID(src)
    }

    static func enabledLayoutIDs() -> [String] {
        let filter = [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else { return [] }
        return list.compactMap { sourceID($0) }
    }

    @discardableResult
    static func selectSource(_ id: String) -> Bool {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
              let src = list.first else { return false }
        return TISSelectInputSource(src) == OSStatus(noErr)
    }

    // ------------------------------------------------------------ защита
    /// [SECURITY] системный «защищённый ввод» включён (в фокусе поле пароля)
    static func secureInput() -> Bool { IsSecureEventInputEnabled() }

    static func accessibilityTrusted(prompt: Bool = false) -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    static func frontBundleID() -> String {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
    }

    // ------------------------------------------------------------ Accessibility
    private static func focusedElement() -> AXUIElement? {
        let sys = AXUIElementCreateSystemWide()
        _ = AXUIElementSetMessagingTimeout(sys, 0.3)     // [SECURITY] зависшее приложение не блокирует нас надолго
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &v) == .success,
              let value = v, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let el = value as! AXUIElement
        _ = AXUIElementSetMessagingTimeout(el, 0.3)
        return el
    }

    private static func stringAttr(_ el: AXUIElement, _ name: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return v as? String
    }

    private static func isSecureField(_ el: AXUIElement) -> Bool {
        stringAttr(el, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String)
    }

    enum Verify { case ok, mismatch, secure, unknown }

    /// [SECURITY] Проверить, что прямо перед курсором стоит именно `expected`
    static func verifyBeforeCaret(_ expected: String) -> Verify {
        guard let el = focusedElement() else { return .unknown }
        if isSecureField(el) { return .secure }
        var rv: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &rv) == .success,
              let rangeVal = rv, CFGetTypeID(rangeVal) == AXValueGetTypeID() else { return .unknown }
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(rangeVal as! AXValue, .cfRange, &range) else { return .unknown }
        if range.length > 0 { return .mismatch }              // есть выделение — Backspace сотрёт его
        let n = expected.utf16.count                          // Accessibility считает в UTF-16
        if range.location < n { return .mismatch }

        var actual: String? = nil
        var want = CFRange(location: range.location - n, length: n)
        if let param = AXValueCreate(.cfRange, &want) {
            var out: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString,
                                                          param, &out) == .success {
                actual = out as? String
            }
        }
        if actual == nil, let full = stringAttr(el, kAXValueAttribute) {
            let ns = full as NSString
            if ns.length >= range.location { actual = ns.substring(with: NSRange(location: range.location - n, length: n)) }
        }
        guard let a = actual else { return .unknown }
        return Detector.lower(a) == Detector.lower(expected) ? .ok : .mismatch
    }

    enum Selection { case text(String), empty, unavailable, secure }

    static func selectedTextViaAX() -> Selection {
        guard let el = focusedElement() else { return .unavailable }
        if isSecureField(el) { return .secure }
        guard let s = stringAttr(el, kAXSelectedTextAttribute) else { return .unavailable }
        return s.isEmpty ? .empty : .text(s)
    }

    // ------------------------------------------------------------ буфер обмена
    static var pasteboardChangeCount: Int { NSPasteboard.general.changeCount }

    /// снимок всего содержимого буфера обмена (все элементы и типы)
    static func savePasteboard() -> [[NSPasteboard.PasteboardType: Data]] {
        (NSPasteboard.general.pasteboardItems ?? []).map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { if let data = item.data(forType: t) { d[t] = data } }
            return d
        }
    }

    static func restorePasteboard(_ saved: [[NSPasteboard.PasteboardType: Data]]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let items: [NSPasteboardItem] = saved.map { d in
            let it = NSPasteboardItem()
            for (t, data) in d { it.setData(data, forType: t) }
            return it
        }
        if !items.isEmpty { pb.writeObjects(items) }
    }

    static func pasteboardString() -> String? { NSPasteboard.general.string(forType: .string) }

    /// [SECURITY] запись помечена как временная/скрытая (nspasteboard.org):
    /// менеджеры буфера обмена её не сохраняют
    static func writeTransient(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let it = NSPasteboardItem()
        it.setString(s, forType: .string)
        it.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        it.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pb.writeObjects([it])
    }
}
