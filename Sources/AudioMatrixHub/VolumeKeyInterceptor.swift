import Foundation
import AppKit
import ApplicationServices

public enum VolumeKeyAction {
    case stepUp
    case stepDown
    case toggleMute
}

public final class VolumeKeyInterceptor {
    public static let shared = VolumeKeyInterceptor()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    public var onVolumeKey: ((VolumeKeyAction) -> Void)?
    public var shouldIntercept: (() -> Bool)?

    private init() {}

    public func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    public func requestAccessibilityPermission() -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @discardableResult
    public func start() -> Bool {
        if eventTap != nil {
            return true
        }
        guard isAccessibilityTrusted() else {
            return false
        }
        let mask: CGEventMask = (1 << 14) // NX_SYSDEFINED
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let interceptor = Unmanaged<VolumeKeyInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
                return interceptor.handleEvent(type: type, event: event)
            },
            userInfo: selfPtr
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.runLoopSource = source
        return true
    }

    public func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let src = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        guard type.rawValue == 14 else {
            return Unmanaged.passUnretained(event)
        }
        guard shouldIntercept?() == true else {
            return Unmanaged.passUnretained(event)
        }

        guard let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }

        let data1 = nsEvent.data1
        let keyCode = Int((data1 & 0xFFFF_0000) >> 16)
        let keyFlags = data1 & 0x0000_FFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        let isKeyDown = (keyState == 0xA)
        let isKeyUp = (keyState == 0xB)

        let action: VolumeKeyAction?
        switch keyCode {
        case 0: action = .stepUp     // NX_KEYTYPE_SOUND_UP
        case 1: action = .stepDown   // NX_KEYTYPE_SOUND_DOWN
        case 7: action = .toggleMute // NX_KEYTYPE_MUTE
        default: action = nil
        }

        guard let mapped = action else {
            return Unmanaged.passUnretained(event)
        }

        if isKeyDown {
            DispatchQueue.main.async { [weak self] in
                self?.onVolumeKey?(mapped)
            }
        }
        if isKeyDown || isKeyUp {
            return nil
        }
        return Unmanaged.passUnretained(event)
    }
}

@MainActor
public final class VolumeHUDController {
    public static let shared = VolumeHUDController()

    private var panel: NSPanel?
    private var hideWorkItem: DispatchWorkItem?
    private let titleLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()

    private init() {}

    public func show(masterDB: Float, targetDBA: Float, muted: Bool) {
        ensurePanel()
        guard let panel else { return }

        if muted || masterDB <= -59.9 {
            titleLabel.stringValue = "Muted"
            subLabel.stringValue = "SPL Guard"
            progress.doubleValue = 0.0
        } else {
            titleLabel.stringValue = String(format: "%+.1f dB", masterDB)
            subLabel.stringValue = String(format: "Target %.1f dBA", targetDBA)
            progress.doubleValue = Double((masterDB + 60.0) / 60.0)
        }

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let f = screen.visibleFrame
            let w: CGFloat = 196
            let h: CGFloat = 64
            let x = f.midX - w * 0.5
            let y = f.minY + 92
            panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
        }

        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        hideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                self?.panel?.animator().alphaValue = 0.0
            } completionHandler: { [weak self] in
                Task { @MainActor in
                    if (self?.panel?.alphaValue ?? 0.0) <= 0.05 {
                        self?.panel?.orderOut(nil)
                    }
                }
            }
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.15, execute: item)
    }

    private func ensurePanel() {
        if panel != nil { return }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 196, height: 64),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.ignoresMouseEvents = true
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .transient]

        let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 196, height: 64))
        bg.material = .hudWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 12
        bg.layer?.masksToBounds = true

        titleLabel.frame = NSRect(x: 14, y: 34, width: 88, height: 20)
        titleLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .labelColor

        subLabel.frame = NSRect(x: 96, y: 35, width: 88, height: 18)
        subLabel.alignment = .right
        subLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        subLabel.textColor = .secondaryLabelColor

        progress.frame = NSRect(x: 14, y: 14, width: 168, height: 10)
        progress.isIndeterminate = false
        progress.minValue = 0.0
        progress.maxValue = 1.0
        progress.controlSize = .small

        bg.addSubview(titleLabel)
        bg.addSubview(subLabel)
        bg.addSubview(progress)
        p.contentView = bg
        panel = p
    }
}
