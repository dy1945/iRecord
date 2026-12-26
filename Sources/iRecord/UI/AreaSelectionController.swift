import AppKit
import CoreGraphics

/// Presents a dimmed, full-screen overlay on every display with a Kap-style
/// floating capture toolbar (crop · window · ● record · fullscreen · ⋯).
///
/// The user drags a rectangle (or uses the fullscreen button), then presses the
/// red record button. Reports the chosen region in **global Cocoa coordinates**
/// (bottom-left origin) plus the display it belongs to.
@MainActor
final class AreaSelectionController {
    static let shared = AreaSelectionController()

    private var windows: [NSWindow] = []
    private var onConfirm: ((CGRect, CGDirectDisplayID) -> Void)?
    private var onCancel: (() -> Void)?
    private var onWindowMode: (() -> Void)?

    func begin(onConfirm: @escaping (CGRect, CGDirectDisplayID) -> Void,
               onCancel: @escaping () -> Void,
               onWindowMode: @escaping () -> Void) {
        dismiss()
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        self.onWindowMode = onWindowMode

        let mouse = NSEvent.mouseLocation
        let primaryScreen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main

        for screen in NSScreen.screens {
            let isPrimary = (screen == primaryScreen)
            let window = SelectionWindow(screen: screen, isPrimary: isPrimary)
            window.selectionDelegate = self
            window.makeKeyAndOrderFront(nil)
            windows.append(window)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func dismiss() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
    }

    fileprivate func confirm(globalRect: CGRect) {
        guard globalRect.width >= 8, globalRect.height >= 8 else { return }
        let displayID = ScreenInfo.displayID(containing: CGPoint(x: globalRect.midX, y: globalRect.midY))
        let cb = onConfirm
        dismiss()
        cb?(globalRect, displayID)
    }

    fileprivate func cancel() {
        let cb = onCancel
        dismiss()
        cb?()
    }

    fileprivate func switchToWindowMode() {
        let cb = onWindowMode
        dismiss()
        cb?()
    }
}

// MARK: - Window

private final class SelectionWindow: NSWindow {
    weak var selectionDelegate: AreaSelectionController?
    private let selectionView: SelectionView

    init(screen: NSScreen, isPrimary: Bool) {
        selectionView = SelectionView(isPrimary: isPrimary)
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        self.setFrame(screen.frame, display: true)
        self.isOpaque = false
        self.backgroundColor = .clear
        self.level = .screenSaver
        self.ignoresMouseEvents = false
        self.hasShadow = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.acceptsMouseMovedEvents = true
        selectionView.frame = NSRect(origin: .zero, size: screen.frame.size)
        selectionView.window_screenFrame = screen.frame
        selectionView.onConfirmLocalRect = { [weak self] localRect in
            let global = CGRect(x: screen.frame.origin.x + localRect.origin.x,
                                y: screen.frame.origin.y + localRect.origin.y,
                                width: localRect.width, height: localRect.height)
            self?.selectionDelegate?.confirm(globalRect: global)
        }
        selectionView.onCancel = { [weak self] in self?.selectionDelegate?.cancel() }
        selectionView.onWindowMode = { [weak self] in self?.selectionDelegate?.switchToWindowMode() }
        self.contentView = selectionView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - View

/// Keeps the original rectangle until a real drag begins. A click and release
/// inside an existing selection must never move or replace it.
struct RecordingAreaSelection {
    private(set) var rect: CGRect
    private(set) var hasSelection: Bool
    private var pressPoint: CGPoint?
    private var originalRect: CGRect = .zero
    private var hit: ShotSelectionHit = .none
    private(set) var isDragging = false

    init(rect: CGRect = .zero, hasSelection: Bool = false) {
        self.rect = rect
        self.hasSelection = hasSelection
    }

    mutating func select(_ rect: CGRect) {
        self.rect = rect
        hasSelection = true
        release()
    }

    mutating func press(at point: CGPoint) {
        pressPoint = point
        originalRect = rect
        hit = hasSelection ? ShotSelectionGeometry.hitTest(point, in: rect) : .none
        isDragging = false
    }

    mutating func drag(to point: CGPoint, within bounds: CGRect) {
        guard let start = pressPoint else { return }
        let point = CGPoint(x: max(bounds.minX, min(bounds.maxX, point.x)),
                            y: max(bounds.minY, min(bounds.maxY, point.y)))
        let delta = CGPoint(x: point.x - start.x, y: point.y - start.y)
        guard isDragging || hypot(delta.x, delta.y) >= 3 else { return }
        isDragging = true
        switch hit {
        case .move:
            rect = ShotSelectionGeometry.moved(originalRect, delta: delta, within: bounds)
        case .resize(let handle):
            rect = ShotSelectionGeometry.resized(originalRect, handle: handle, delta: delta, within: bounds)
        case .none:
            rect = CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                          width: abs(delta.x), height: abs(delta.y))
            hasSelection = true
        }
    }

    mutating func release() {
        pressPoint = nil
        hit = .none
        isDragging = false
    }
}

private final class SelectionView: NSView {
    var window_screenFrame: CGRect = .zero
    var onConfirmLocalRect: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?
    var onWindowMode: (() -> Void)?

    private let isPrimary: Bool
    private var selection = RecordingAreaSelection()
    private var currentRect: CGRect { selection.rect }
    private var hasSelection: Bool { selection.hasSelection }

    private var toolbar: CaptureToolbarView!

    init(isPrimary: Bool) {
        self.isPrimary = isPrimary
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        NSCursor.crosshair.set()

        if toolbar == nil {
            toolbar = CaptureToolbarView(
                onCrop: { [weak self] in self?.window?.makeFirstResponder(self) },
                onWindow: { [weak self] in self?.onWindowMode?() },
                onRecord: { [weak self] in self?.confirm() },
                onFullscreen: { [weak self] in self?.selectFullScreen() },
                onMore: { [weak self] sender in self?.showMoreMenu(sender) })
            addSubview(toolbar)
        }

        // The primary screen starts with a default centred selection so the
        // toolbar is visible immediately (matching Kap).
        if isPrimary {
            let w = bounds.width * 0.6
            let h = bounds.height * 0.5
            selection.select(CGRect(x: bounds.midX - w/2, y: bounds.midY - h/2, width: w, height: h).integral)
            layoutToolbar()
        } else {
            toolbar.isHidden = true
        }
        needsDisplay = true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        guard hasSelection else { return }
        let r = currentRect
        let s = ShotSelectionGeometry.hitSlop
        addCursorRect(r.insetBy(dx: s, dy: s), cursor: .arrow)
        addCursorRect(CGRect(x: r.minX + s, y: r.minY - s, width: max(0, r.width - 2*s), height: 2*s), cursor: .resizeUpDown)
        addCursorRect(CGRect(x: r.minX + s, y: r.maxY - s, width: max(0, r.width - 2*s), height: 2*s), cursor: .resizeUpDown)
        addCursorRect(CGRect(x: r.minX - s, y: r.minY + s, width: 2*s, height: max(0, r.height - 2*s)), cursor: .resizeLeftRight)
        addCursorRect(CGRect(x: r.maxX - s, y: r.minY + s, width: 2*s, height: max(0, r.height - 2*s)), cursor: .resizeLeftRight)
        for handle in [ShotSelectionHandle.northWest, .southEast, .northEast, .southWest] {
            let p = ShotSelectionGeometry.handlePoint(handle, in: r)
            let cursor = (handle == .northWest || handle == .southEast)
                ? ShotSelectionCursor.resizeNorthWestSouthEast : ShotSelectionCursor.resizeNorthEastSouthWest
            addCursorRect(CGRect(x: p.x - s, y: p.y - s, width: 2*s, height: 2*s), cursor: cursor)
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        // Clicks on the toolbar are handled by its buttons.
        if let tb = toolbar, !tb.isHidden, tb.frame.contains(p) { return }
        selection.press(at: p)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        selection.drag(to: p, within: bounds)
        if selection.isDragging {
            toolbar.isHidden = true
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let didDrag = selection.isDragging
        selection.release()
        if event.clickCount >= 2 && !didDrag { confirm(); return }
        layoutToolbar()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onCancel?()              // Escape
        case 36, 76: confirm()            // Return / Enter
        default: super.keyDown(with: event)
        }
    }

    // MARK: Actions

    private func selectFullScreen() {
        selection.select(bounds)
        layoutToolbar()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private func confirm() {
        let rect = hasSelection ? currentRect : bounds
        guard rect.width >= 8, rect.height >= 8 else { return }
        onConfirmLocalRect?(rect.integral)
    }

    private func showMoreMenu(_ sender: NSView) {
        let menu = NSMenu()
        let c = RecordingController.shared

        func toggle(_ title: String, _ on: Bool, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        toggle(L10n.tr("Show Cursor", "显示光标"), c.showsCursor, #selector(toggleCursor))
        toggle(L10n.tr("Highlight Clicks", "点击高亮"), c.highlightClicks, #selector(toggleClicks))
        toggle(L10n.tr("System Audio", "系统声音"), c.captureSystemAudio, #selector(toggleSystemAudio))
        // Access is checked when recording starts: an alert here would open
        // behind this overlay.
        if PermissionsManager.supportsMicrophoneCapture {
            toggle(L10n.tr("Microphone", "麦克风"), c.captureMicrophone, #selector(toggleMic))
        }
        menu.addItem(.separator())
        let fps30 = NSMenuItem(title: L10n.tr("Capture 30 FPS", "采集 30 FPS"), action: #selector(setFPS30), keyEquivalent: "")
        fps30.target = self; fps30.state = c.captureFPS == 30 ? .on : .off
        let fps60 = NSMenuItem(title: L10n.tr("Capture 60 FPS", "采集 60 FPS"), action: #selector(setFPS60), keyEquivalent: "")
        fps60.target = self; fps60.state = c.captureFPS == 60 ? .on : .off
        menu.addItem(fps30); menu.addItem(fps60)
        menu.addItem(.separator())
        let cancelItem = NSMenuItem(title: L10n.tr("Cancel", "取消"), action: #selector(cancelFromMenu), keyEquivalent: "")
        cancelItem.target = self
        menu.addItem(cancelItem)

        let p = NSPoint(x: 0, y: sender.bounds.height + 4)
        menu.popUp(positioning: nil, at: p, in: sender)
    }

    @objc private func toggleCursor() { RecordingController.shared.showsCursor.toggle() }
    @objc private func toggleClicks() { RecordingController.shared.highlightClicks.toggle() }
    @objc private func toggleSystemAudio() { RecordingController.shared.captureSystemAudio.toggle() }
    @objc private func toggleMic() { RecordingController.shared.captureMicrophone.toggle() }
    @objc private func setFPS30() { RecordingController.shared.captureFPS = 30 }
    @objc private func setFPS60() { RecordingController.shared.captureFPS = 60 }
    @objc private func cancelFromMenu() { onCancel?() }

    // MARK: Layout

    private func layoutToolbar() {
        guard hasSelection, currentRect.width >= 8, currentRect.height >= 8 else {
            toolbar.isHidden = true
            return
        }
        let size = toolbar.fittingSize
        var y = currentRect.minY - size.height - 14
        if y < 12 { y = currentRect.minY + 14 }                       // inside if no room below
        if y + size.height > bounds.height - 12 { y = currentRect.midY - size.height/2 }
        var x = currentRect.midX - size.width/2
        x = max(12, min(x, bounds.width - size.width - 12))
        toolbar.setFrameOrigin(NSPoint(x: x, y: y))
        toolbar.isHidden = false
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()

        guard hasSelection, currentRect.width > 0, currentRect.height > 0 else {
            if isPrimary { drawHint() }
            return
        }

        // Punch out the selection.
        NSGraphicsContext.current?.cgContext.setBlendMode(.copy)
        NSColor.clear.setFill()
        currentRect.fill()
        NSGraphicsContext.current?.cgContext.setBlendMode(.normal)

        // Border + handles.
        let path = NSBezierPath(rect: currentRect)
        path.lineWidth = 2
        NSColor.white.setStroke()
        path.stroke()
        drawHandles(for: currentRect)
        drawDimensions(for: currentRect)
    }

    private func drawHandles(for r: CGRect) {
        let pts = [
            CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
            CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY),
            CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)
        ]
        NSColor.white.setFill()
        for p in pts {
            let d: CGFloat = 6
            NSBezierPath(ovalIn: CGRect(x: p.x - d/2, y: p.y - d/2, width: d, height: d)).fill()
        }
    }

    private func drawDimensions(for r: CGRect) {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let text = "\(Int(r.width * scale)) × \(Int(r.height * scale))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let pad: CGFloat = 6
        let box = NSRect(x: r.midX - size.width/2 - pad, y: r.maxY + 6,
                         width: size.width + pad*2, height: size.height + pad)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        (text as NSString).draw(at: NSPoint(x: box.minX + pad, y: box.minY + pad/2), withAttributes: attrs)
    }

    private func drawHint() {
        let text = L10n.tr("Drag to select an area, or use the toolbar  ·  Esc to cancel",
                           "拖拽框选区域，或使用工具栏  ·  Esc 取消")
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let p = NSPoint(x: bounds.midX - size.width/2, y: bounds.midY)
        let box = NSRect(x: p.x - 14, y: p.y - 10, width: size.width + 28, height: size.height + 20)
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        (text as NSString).draw(at: p, withAttributes: attrs)
    }
}

// MARK: - Floating toolbar

private final class CaptureToolbarView: NSView {
    private let onMore: (NSView) -> Void
    private let moreButton: NSButton

    init(onCrop: @escaping () -> Void,
         onWindow: @escaping () -> Void,
         onRecord: @escaping () -> Void,
         onFullscreen: @escaping () -> Void,
         onMore: @escaping (NSView) -> Void) {
        self.onMore = onMore

        func iconButton(_ symbol: String, _ handler: @escaping () -> Void) -> NSButton {
            let b = HandlerButton(handler: handler)
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)
            b.imageScaling = .scaleProportionallyUpOrDown
            b.isBordered = false
            b.bezelStyle = .regularSquare
            b.contentTintColor = .white
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 34).isActive = true
            b.heightAnchor.constraint(equalToConstant: 34).isActive = true
            return b
        }

        let cropButton = iconButton("crop", onCrop)
        let windowButton = iconButton("macwindow", onWindow)
        let fullscreenButton = iconButton("viewfinder", onFullscreen)
        moreButton = iconButton("ellipsis", { })

        // Big red record button.
        let recordButton = HandlerButton(handler: onRecord)
        recordButton.isBordered = false
        recordButton.bezelStyle = .regularSquare
        recordButton.image = Self.recordImage()
        recordButton.translatesAutoresizingMaskIntoConstraints = false
        recordButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        recordButton.heightAnchor.constraint(equalToConstant: 44).isActive = true

        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 56))
        moreButton.target = nil
        (moreButton as? HandlerButton)?.handlerOverride = { [weak self] in
            guard let self else { return }
            self.onMore(self.moreButton)
        }

        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.92).cgColor
        layer?.cornerRadius = 14

        let stack = NSStackView(views: [cropButton, windowButton, recordButton, fullscreenButton, moreButton])
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var fittingSize: NSSize { NSSize(width: 280, height: 56) }

    private static func recordImage() -> NSImage {
        let size = NSSize(width: 30, height: 30)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: NSRect(x: 2, y: 2, width: 26, height: 26)).fill()
        NSColor.white.withAlphaComponent(0.9).setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: 28, height: 28))
        ring.lineWidth = 2
        ring.stroke()
        img.unlockFocus()
        img.isTemplate = false
        return img
    }
}

/// Simple block-based NSButton.
private final class HandlerButton: NSButton {
    private let handler: () -> Void
    var handlerOverride: (() -> Void)?

    init(handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        title = ""
        target = self
        action = #selector(fire)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func fire() { (handlerOverride ?? handler)() }
}
