import AppKit
import Carbon.HIToolbox

private let previewHotkeySignature: OSType = 0x4D537450 // MStP

private enum PreviewShortcut: UInt32, CaseIterable {
    case point = 1
    case region = 2

    var keyCode: UInt32 {
        switch self {
        case .point: UInt32(kVK_ANSI_C)
        case .region: UInt32(kVK_ANSI_R)
        }
    }

    var title: String {
        switch self {
        case .point: "Point and ask"
        case .region: "Select an area"
        }
    }
}

private let previewHotkeyHandler: EventHandlerUPP = { _, event, context in
    guard let event, let context, Thread.isMainThread else { return OSStatus(eventNotHandledErr) }
    var identifier = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
        nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier
    )
    guard status == noErr, identifier.signature == previewHotkeySignature,
          let shortcut = PreviewShortcut(rawValue: identifier.id) else {
        return OSStatus(eventNotHandledErr)
    }

    let owner = Unmanaged<PreviewHotkeys>.fromOpaque(context).takeUnretainedValue()
    return MainActor.assumeIsolated {
        owner.receive(shortcut) ? noErr : OSStatus(eventNotHandledErr)
    }
}

@MainActor
final class PreviewHotkeys {
    private let point: () -> Void
    private let region: () -> Void
    private let onError: (String?) -> Void
    private let notifications = NSWorkspace.shared.notificationCenter
    private var activationObserver: NSObjectProtocol?
    private var eventHandler: EventHandlerRef?
    private var registeredHotkeys: [PreviewShortcut: EventHotKeyRef] = [:]
    private var registrationAttempted = false
    private var useAlternate = false
    private var isEnabled: Bool

    init(
        enabled: Bool = true,
        point: @escaping () -> Void,
        region: @escaping () -> Void,
        onError: @escaping (String?) -> Void
    ) {
        self.isEnabled = enabled
        self.point = point
        self.region = region
        self.onError = onError

        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(
            GetApplicationEventTarget(), previewHotkeyHandler, 1, &event,
            Unmanaged.passUnretained(self).toOpaque(), &eventHandler
        )
        guard result == noErr else {
            if isEnabled { reportHandlerError() }
            return
        }

        activationObserver = notifications.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshRegistration() }
        }
        refreshRegistration()
    }

    deinit {
        if let activationObserver { notifications.removeObserver(activationObserver) }
        for hotkey in registeredHotkeys.values { UnregisterEventHotKey(hotkey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled {
            refreshRegistration()
        } else {
            unregister()
            onError(nil)
        }
    }

    func setUseAlternate(_ enabled: Bool) {
        guard enabled != useAlternate else { return }
        useAlternate = enabled
        unregister()
        onError(nil)
        refreshRegistration()
    }

    fileprivate func receive(_ shortcut: PreviewShortcut) -> Bool {
        guard canRegister, registeredHotkeys[shortcut] != nil else { return false }
        switch shortcut {
        case .point: point()
        case .region: region()
        }
        return true
    }

    private func refreshRegistration() {
        guard isEnabled else { return }
        guard eventHandler != nil else {
            reportHandlerError()
            return
        }
        guard canRegister else {
            unregister()
            return
        }
        guard !registrationAttempted else { return }
        registrationAttempted = true

        let modifiers = UInt32(controlKey | optionKey | (useAlternate ? shiftKey : 0))
        var unavailable: [String] = []
        for shortcut in PreviewShortcut.allCases {
            var reference: EventHotKeyRef?
            let identifier = EventHotKeyID(signature: previewHotkeySignature, id: shortcut.rawValue)
            let status = RegisterEventHotKey(
                shortcut.keyCode, modifiers, identifier, GetApplicationEventTarget(),
                OptionBits(kEventHotKeyExclusive), &reference
            )
            if status == noErr, let reference {
                registeredHotkeys[shortcut] = reference
            } else {
                unavailable.append(shortcut.title)
            }
        }

        if unavailable.isEmpty {
            onError(nil)
        } else {
            let actions = unavailable.joined(separator: " and ")
            onError("Margin Study couldn’t register \(actions) shortcuts. Try the alternate shortcuts in Settings.")
        }
    }

    private var canRegister: Bool {
        guard isEnabled, let foreground = NSWorkspace.shared.frontmostApplication else { return false }
        return PreviewCapture.supportsApplication(foreground)
    }

    private func reportHandlerError() {
        onError("Margin Study couldn’t register its shortcuts outside the app.")
    }

    private func unregister() {
        for hotkey in registeredHotkeys.values { UnregisterEventHotKey(hotkey) }
        registeredHotkeys.removeAll()
        registrationAttempted = false
    }
}

@MainActor
final class PreviewSelection {
    private let notifications = NSWorkspace.shared.notificationCenter
    private var activationObserver: NSObjectProtocol?
    private var panel: SelectionPanel?
    private var completion: ((CGRect?) -> Void)?

    deinit {
        if let activationObserver { notifications.removeObserver(activationObserver) }
    }

    func select(in frame: CGRect, near pointer: CGPoint, processID: pid_t, completion: @escaping (CGRect?) -> Void) {
        present(in: frame, near: pointer, processID: processID, choosingPoint: false, completion: completion)
    }

    func pickPoint(in frame: CGRect, near pointer: CGPoint, processID: pid_t, completion: @escaping (CGPoint?) -> Void) {
        present(in: frame, near: pointer, processID: processID, choosingPoint: true) { completion($0?.origin) }
    }

    private func present(
        in frame: CGRect, near pointer: CGPoint, processID: pid_t, choosingPoint: Bool,
        completion: @escaping (CGRect?) -> Void
    ) {
        cancel()
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == processID,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) else {
            completion(nil)
            return
        }
        let overlay = frame.intersection(screen.frame)
        guard !overlay.isNull, overlay.width >= 12, overlay.height >= 12 else {
            completion(nil)
            return
        }

        let panel = SelectionPanel(
            contentRect: overlay, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false, screen: screen
        )
        panel.setFrame(overlay, display: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.level = .floating
        panel.collectionBehavior = [.transient, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false

        let surface = SelectionSurface(frame: CGRect(origin: .zero, size: overlay.size),
                                       choosingPoint: choosingPoint) { [weak self] chosen in
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == processID else {
                self?.cancel()
                return
            }
            let global = chosen?.offsetBy(dx: overlay.minX, dy: overlay.minY)
            self?.finish(global)
        }
        panel.contentView = surface
        self.panel = panel
        self.completion = completion
        activationObserver = notifications.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != processID {
                    self?.cancel()
                }
            }
        }

        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(surface)
    }

    func cancel() {
        finish(nil)
    }

    private func finish(_ rectangle: CGRect?) {
        guard let completion else { return }
        self.completion = nil
        if let activationObserver {
            notifications.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        panel?.orderOut(nil)
        panel?.close()
        panel = nil

        if let rectangle {
            // Give AppKit a turn to remove the panel before a capture begins.
            DispatchQueue.main.async { completion(rectangle) }
        } else {
            completion(nil)
        }
    }
}

private final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class SelectionSurface: NSView {
    private let complete: (CGRect?) -> Void
    private let choosingPoint: Bool
    private var dragStart: CGPoint?
    private var selection: CGRect?

    init(frame: CGRect, choosingPoint: Bool, complete: @escaping (CGRect?) -> Void) {
        self.complete = complete
        self.choosingPoint = choosingPoint
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(choosingPoint ? "Choose a practice question" : "Select an area in the window")
        setAccessibilityHelp(choosingPoint
            ? "Click the practice question. Press Escape to cancel."
            : "Drag around a practice question. Press Escape to cancel.")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        guard !choosingPoint else { return }
        dragStart = position(for: event)
        selection = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        updateSelection(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if choosingPoint {
            complete(CGRect(origin: position(for: event), size: .zero))
            return
        }
        updateSelection(with: event)
        if let selection, selection.width >= 24, selection.height >= 24 {
            complete(selection)
        } else {
            dragStart = nil
            selection = nil
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) {
            cancelOperation(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        complete(nil)
    }

    override func draw(_ dirtyRect: CGRect) {
        super.draw(dirtyRect)
        NSColor.black.withAlphaComponent(choosingPoint ? 0.16 : 0.42).setFill()
        let shade = NSBezierPath(rect: bounds)
        if let selection, !selection.isEmpty {
            shade.appendRect(selection)
            shade.windingRule = .evenOdd
            shade.fill()

            NSColor.white.setStroke()
            let border = NSBezierPath(rect: selection)
            border.lineWidth = 1
            border.stroke()
        } else {
            shade.fill()
        }
    }

    private func updateSelection(with event: NSEvent) {
        guard let start = dragStart else { return }
        let end = position(for: event)
        selection = CGRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: abs(end.x - start.x), height: abs(end.y - start.y)
        )
        needsDisplay = true
    }

    private func position(for event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(
            x: min(bounds.maxX, max(bounds.minX, point.x)),
            y: min(bounds.maxY, max(bounds.minY, point.y))
        )
    }
}
