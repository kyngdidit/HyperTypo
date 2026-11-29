// EventTap.swift — перехват клавиатуры и мыши (CGEventTap) и сторож доступа.

import AppKit

final class EventTap {
    private let engine: Engine
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var watchdog: Timer?
    private var warnedNoAccess = false
    /// уведомить о потере доступа (подключает AppDelegate)
    var onAccessLost: () -> Void = {}

    init(engine: Engine) { self.engine = engine }

    var isRunning: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    /// Создать перехватчик. Без «Универсального доступа» macOS его не создаст — вернётся false.
    @discardableResult
    func start() -> Bool {
        stopTap()
        guard MacSystem.accessibilityTrusted() else { return false }
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.rightMouseDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                        options: .defaultTap, eventsOfInterest: mask,
                                        callback: eventTapCallback, userInfo: refcon) else { return false }
        tap = t
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        warnedNoAccess = false
        return true
    }

    private func stopTap() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil; source = nil
    }

    func stop() {
        watchdog?.invalidate(); watchdog = nil
        stopTap()
        engine.halt()
    }

    /// Сторож: раз в 3 секунды проверяет доступ и состояние перехвата.
    /// [SECURITY/BUG] Без «Универсального доступа» перехват НЕ включается снова: в версии для
    /// Hammerspoon сторож включал его раз за разом и мог продлить зависание ввода при смене прав.
    func startWatchdog() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.checkHealth()
        }
    }

    private func checkHealth() {
        if !MacSystem.accessibilityTrusted() {
            if tap != nil {
                stopTap()
                engine.halt()
            }
            if !warnedNoAccess { warnedNoAccess = true; onAccessLost() }
            return
        }
        warnedNoAccess = false
        if tap == nil { start() }
        else if let t = tap, !CGEvent.tapIsEnabled(tap: t) { engine.reset(); CGEvent.tapEnable(tap: t, enable: true) }
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout:
            // колбэк не уложился во время — macOS отключила перехват; включаем обратно, если доступ есть
            engine.reset()
            if let t = tap, MacSystem.accessibilityTrusted() { CGEvent.tapEnable(tap: t, enable: true) }
            return Unmanaged.passUnretained(event)
        case .tapDisabledByUserInput:
            // отключено системой (например, при смене прав) — решает сторож
            engine.reset()
            return Unmanaged.passUnretained(event)
        default:
            return engine.handle(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
        }
    }
}

private func eventTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
    let me = Unmanaged<EventTap>.fromOpaque(refcon).takeUnretainedValue()
    return me.handle(type: type, event: event)
}
