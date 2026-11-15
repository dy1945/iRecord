import AppKit

/// Selection cursor: a familiar pointer plus a compact blue add badge. The
/// arrow makes the hotspot and drag direction clearer than a bare crosshair.
enum ShotSelectionCursor {
    static let cursor: NSCursor = {
        let size = NSSize(width: 30, height: 34)
        let image = NSImage(size: size, flipped: false) { _ in
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 3, y: 31))
            arrow.line(to: NSPoint(x: 3, y: 8))
            arrow.line(to: NSPoint(x: 9, y: 13))
            arrow.line(to: NSPoint(x: 13, y: 4))
            arrow.line(to: NSPoint(x: 17, y: 6))
            arrow.line(to: NSPoint(x: 13, y: 15))
            arrow.line(to: NSPoint(x: 21, y: 15))
            arrow.close()
            NSColor.black.withAlphaComponent(0.9).setStroke()
            arrow.lineWidth = 3
            arrow.lineJoinStyle = .round
            arrow.stroke()
            NSColor.white.setFill()
            arrow.fill()

            let badge = NSRect(x: 15, y: 16, width: 14, height: 14)
            NSColor.black.withAlphaComponent(0.88).setFill()
            NSBezierPath(ovalIn: badge.insetBy(dx: -1.5, dy: -1.5)).fill()
            NSColor.systemBlue.setFill()
            NSBezierPath(ovalIn: badge).fill()
            NSColor.white.setStroke()
            let plus = NSBezierPath()
            plus.lineWidth = 2
            plus.lineCapStyle = .round
            plus.move(to: NSPoint(x: badge.midX - 3.5, y: badge.midY))
            plus.line(to: NSPoint(x: badge.midX + 3.5, y: badge.midY))
            plus.move(to: NSPoint(x: badge.midX, y: badge.midY - 3.5))
            plus.line(to: NSPoint(x: badge.midX, y: badge.midY + 3.5))
            plus.stroke()
            return true
        }
        image.isTemplate = false
        return NSCursor(image: image, hotSpot: NSPoint(x: 3, y: 3))
    }()

    /// Outside a locked crop: keep the same visible arrow, with a prohibition
    /// badge below it to distinguish the double-click-to-finish area.
    static let outsideCursor: NSCursor = {
        let image = NSImage(size: NSSize(width: 30, height: 48), flipped: false) { _ in
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 3, y: 45))
            arrow.line(to: NSPoint(x: 3, y: 22))
            arrow.line(to: NSPoint(x: 9, y: 27))
            arrow.line(to: NSPoint(x: 13, y: 18))
            arrow.line(to: NSPoint(x: 17, y: 20))
            arrow.line(to: NSPoint(x: 13, y: 29))
            arrow.line(to: NSPoint(x: 21, y: 29))
            arrow.close()
            NSColor.black.withAlphaComponent(0.9).setStroke()
            arrow.lineWidth = 3
            arrow.lineJoinStyle = .round
            arrow.stroke()
            NSColor.white.setFill()
            arrow.fill()

            let badge = NSRect(x: 8, y: 2, width: 14, height: 14)
            NSColor.black.withAlphaComponent(0.9).setFill()
            NSBezierPath(ovalIn: badge.insetBy(dx: -2, dy: -2)).fill()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: badge).fill()
            NSColor.systemRed.setStroke()
            let ring = NSBezierPath(ovalIn: badge.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 2.5
            ring.stroke()
            let slash = NSBezierPath()
            slash.lineWidth = 2.5
            slash.lineCapStyle = .round
            slash.move(to: NSPoint(x: badge.minX + 3, y: badge.maxY - 3))
            slash.line(to: NSPoint(x: badge.maxX - 3, y: badge.minY + 3))
            slash.stroke()
            return true
        }
        image.isTemplate = false
        return NSCursor(image: image, hotSpot: NSPoint(x: 3, y: 3))
    }()

    private static func diagonal(_ symbol: String) -> NSCursor {
        guard let source = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else {
            return .crosshair
        }
        let size = NSSize(width: 20, height: 20)
        let image = NSImage(size: size, flipped: false) { rect in
            source.draw(in: rect.insetBy(dx: 1, dy: 1))
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 10, y: 10))
    }

    static let resizeNorthWestSouthEast = diagonal("arrow.up.left.and.arrow.down.right")
    static let resizeNorthEastSouthWest = diagonal("arrow.up.right.and.arrow.down.left")
}

enum ShotSelectionHandle: CaseIterable, Equatable {
    case northWest, north, northEast, east, southEast, south, southWest, west
}

enum ShotSelectionHit: Equatable {
    case none
    case move
    case resize(ShotSelectionHandle)
}

/// Pure selection geometry shared by mouse handling and the headless self-test.
enum ShotSelectionGeometry {
    static let hitSlop: CGFloat = 7
    static let minimumSize: CGFloat = 8

    static func handlePoint(_ handle: ShotSelectionHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .northWest: return CGPoint(x: rect.minX, y: rect.maxY)
        case .north: return CGPoint(x: rect.midX, y: rect.maxY)
        case .northEast: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .east: return CGPoint(x: rect.maxX, y: rect.midY)
        case .southEast: return CGPoint(x: rect.maxX, y: rect.minY)
        case .south: return CGPoint(x: rect.midX, y: rect.minY)
        case .southWest: return CGPoint(x: rect.minX, y: rect.minY)
        case .west: return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    static func hitTest(_ point: CGPoint, in rect: CGRect) -> ShotSelectionHit {
        guard rect.insetBy(dx: -hitSlop, dy: -hitSlop).contains(point) else { return .none }
        let corners: [ShotSelectionHandle] = [.northWest, .northEast, .southEast, .southWest]
        for handle in corners {
            let p = handlePoint(handle, in: rect)
            if abs(point.x - p.x) <= hitSlop, abs(point.y - p.y) <= hitSlop {
                return .resize(handle)
            }
        }
        if point.x >= rect.minX - hitSlop, point.x <= rect.maxX + hitSlop {
            if abs(point.y - rect.maxY) <= hitSlop { return .resize(.north) }
            if abs(point.y - rect.minY) <= hitSlop { return .resize(.south) }
        }
        if point.y >= rect.minY - hitSlop, point.y <= rect.maxY + hitSlop {
            if abs(point.x - rect.maxX) <= hitSlop { return .resize(.east) }
            if abs(point.x - rect.minX) <= hitSlop { return .resize(.west) }
        }
        return rect.contains(point) ? .move : .none
    }

    static func moved(_ rect: CGRect, delta: CGPoint, within bounds: CGRect) -> CGRect {
        var origin = CGPoint(x: rect.origin.x + delta.x, y: rect.origin.y + delta.y)
        origin.x = max(bounds.minX, min(bounds.maxX - rect.width, origin.x))
        origin.y = max(bounds.minY, min(bounds.maxY - rect.height, origin.y))
        return CGRect(origin: origin, size: rect.size)
    }

    static func resized(_ rect: CGRect, handle: ShotSelectionHandle,
                        delta: CGPoint, within bounds: CGRect) -> CGRect {
        var minX = rect.minX, maxX = rect.maxX
        var minY = rect.minY, maxY = rect.maxY
        switch handle {
        case .northWest, .west, .southWest:
            minX = max(bounds.minX, min(rect.maxX - minimumSize, rect.minX + delta.x))
        case .northEast, .east, .southEast:
            maxX = min(bounds.maxX, max(rect.minX + minimumSize, rect.maxX + delta.x))
        default: break
        }
        switch handle {
        case .northWest, .north, .northEast:
            maxY = min(bounds.maxY, max(rect.minY + minimumSize, rect.maxY + delta.y))
        case .southWest, .south, .southEast:
            minY = max(bounds.minY, min(rect.maxY - minimumSize, rect.minY + delta.y))
        default: break
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// The entry-point flows for still screenshots.
@MainActor
final class ScreenshotController {
    static let shared = ScreenshotController()

    private(set) var frozen: [ScreenshotCapture.FrozenDisplay] = []
    private var captureInFlight = false
    private var captureGeneration: UInt64 = 0

    /// Escape/finish invalidates a freeze that has not returned yet as well as
    /// the visible overlay. A late result must never reopen screenshot mode.
    func cancelPendingCapture() {
        captureGeneration &+= 1
        captureInFlight = false
    }

    /// Region screenshot (iShot ⇧A equivalent): freeze screen → select → toolbar.
    func startRegionCapture() {
        ScreenshotCopyToast.shared.hide()
        AppDelegate.shared?.closePopover()
        AppCoordinator.shared.ensureScreenPermission { [weak self] granted in
            guard granted else { return }
            Task { await self?.beginOverlay(scrolling: false) }
        }
    }

    /// Scrolling screenshot: same selection UI, but the toolbar's primary
    /// action starts the scrolling capture engine.
    func startScrollingCapture() {
        ScreenshotCopyToast.shared.hide()
        AppDelegate.shared?.closePopover()
        AppCoordinator.shared.ensureScreenPermission { [weak self] granted in
            guard granted else { return }
            Task { await self?.beginOverlay(scrolling: true) }
        }
    }

    /// Instant full-screen capture of every display (composited), straight to
    /// the clipboard, mirroring iShot's full-screen hotkey.
    func captureFullScreen() {
        ScreenshotCopyToast.shared.hide()
        AppDelegate.shared?.closePopover()
        AppCoordinator.shared.ensureScreenPermission { granted in
            guard granted else { return }
            Task {
                do {
                    let frozen = try await ScreenshotCapture.freezeDisplays()
                    let union = frozen.reduce(CGRect.null) { $0.union($1.frame) }
                    guard let img = ScreenshotCapture.crop(globalRect: union, from: frozen) else { return }
                    ScreenshotFileIO.handleScreenshotCopy(image: NSImage(cgImage: img, size: union.size))
                    NSSound(named: "Tink")?.play()
                } catch { /* permission revoked etc. */ }
            }
        }
    }

    func beginOverlay(
        scrolling: Bool,
        freeze: @MainActor () async throws -> [ScreenshotCapture.FrozenDisplay] = {
            try await ScreenshotCapture.freezeDisplays()
        },
        present: @MainActor ([ScreenshotCapture.FrozenDisplay], Bool) -> Void = {
            ScreenshotOverlayController.shared.begin(frozen: $0, scrolling: $1)
        }
    ) async {
        guard !captureInFlight else { return }
        captureInFlight = true
        captureGeneration &+= 1
        let generation = captureGeneration
        do {
            let result = try await freeze()
            guard captureInFlight, captureGeneration == generation else { return }
            frozen = result
        } catch {
            guard captureGeneration == generation else { return }
            captureInFlight = false
            NSLog("[shot] freezeDisplays failed: %@", error.localizedDescription)
            presentCaptureError(error)
            return
        }
        NSLog("[shot] overlay begin (scrolling=%d), frozen=%d", scrolling, frozen.count)
        present(frozen, scrolling)
    }

    private func presentCaptureError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L10n.tr("Screenshot Failed", "截图失败")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: L10n.tr("OK", "好"))
        alert.runModal()
    }
}

// MARK: - Overlay controller

/// Shows the frozen-screen selection overlay used by both region and scrolling
/// screenshots. The frontmost app's window is suggested up front (iShot-style)
/// without locking it, so hovering still moves the highlight to the window
/// under the cursor; a click locks it, and a drag always starts a manual
/// region. Crosshair guides while hovering; once a selection is locked a floating toolbar offers the iShot action set.
@MainActor
final class ScreenshotOverlayController {
    static let shared = ScreenshotOverlayController()

    private var windows: [NSWindow] = []
    private var frozen: [ScreenshotCapture.FrozenDisplay] = []
    private var candidateWindows: [CGRect] = []
    private var preferredWindow: CGRect?
    private var ocrTask: Task<Void, Never>?
    private weak var activeSelectionView: ShotOverlayView?

    func begin(frozen: [ScreenshotCapture.FrozenDisplay], scrolling: Bool) {
        clearOverlay()
        self.frozen = frozen
        let windowInfo = Self.frontToBackWindows()
        candidateWindows = windowInfo.map(\.frame)
        preferredWindow = Self.preferredWindow(in: windowInfo)
        for d in frozen {
            guard let screen = ScreenInfo.nsScreen(for: d.displayID) else { continue }
            let win = ShotOverlayWindow(screen: screen, frozen: d, scrolling: scrolling)
            win.overlayDelegate = self
            win.shotView.setCandidateWindows(candidateWindows, preferred: preferredWindow)
            win.shotView.onClaimAutoSelection = { [weak self] view in
                self?.clearAutoSelections(except: view)
            }
            win.shotView.hasSelectionInSession = { [weak self] in
                self?.windows.contains { ($0 as? ShotOverlayWindow)?.shotView.hasLockedSelection == true } ?? false
            }
            win.shotView.onCopySelectionInSession = { [weak self] in
                self?.copyCurrentSelection()
            }
            win.shotView.onSelectionStateChanged = { [weak self, weak win] in
                if let view = win?.shotView, view.hasLockedSelection {
                    self?.activeSelectionView = view
                }
                for case let window as ShotOverlayWindow in self?.windows ?? [] {
                    window.shotView.invalidateSelectionCursors()
                }
            }
            win.makeKeyAndOrderFront(nil)
            windows.append(win)
        }
        // Suggest the frontmost window on whichever display contains it.
        for case let win as ShotOverlayWindow in windows { win.shotView.offerFrontmostWindow() }
        NSApp.activate(ignoringOtherApps: true)
    }

    func dismiss() {
        clearOverlay()
        ScreenshotController.shared.cancelPendingCapture()
    }

    private func clearOverlay() {
        ocrTask?.cancel()
        ocrTask = nil
        activeSelectionView = nil
        // The overlay owned the cursor (selection arrow with the + badge).
        // Closing its windows doesn't hand it back, so restore the system
        // arrow now and again once the windows are actually gone.
        NSCursor.arrow.set()
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        DispatchQueue.main.async { NSCursor.arrow.set() }
    }

    private func clearAutoSelections(except view: NSView) {
        for case let win as ShotOverlayWindow in windows where win.shotView !== view {
            win.shotView.clearAutoSelection()
        }
    }

    private func copyCurrentSelection() {
        if let activeSelectionView, activeSelectionView.hasLockedSelection {
            activeSelectionView.copySelectionAndExit()
            return
        }
        windows.compactMap { ($0 as? ShotOverlayWindow)?.shotView }
            .first(where: { $0.hasLockedSelection })?.copySelectionAndExit()
    }

    struct CandidateWindow {
        let frame: CGRect
        let layer: Int
        let pid: pid_t
    }

    /// On-screen windows (front-to-back), converted to global Cocoa coordinates
    /// and excluding our own overlays and tiny utility panels. Includes normal
    /// windows (layer 0), floating panels (layer 3) and open dropdown menus
    /// (pop-up-menu level, 101) so a menu can be hover-framed like any window.
    static func frontToBackWindows() -> [CandidateWindow] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        var windows: [CandidateWindow] = []
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0 || layer == 3 || layer == 101,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != ownPID,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let quartz = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  quartz.width >= 80, quartz.height >= 80 else { continue }
            windows.append(CandidateWindow(frame: ScreenshotCapture.cocoaRect(from: quartz),
                                           layer: layer, pid: pid))
        }
        return windows
    }

    /// The window to suggest when the overlay opens: the frontmost regular
    /// window (layer 0) of the active app. Floating panels and open menus stay
    /// hover candidates but are never suggested, since an always-on-top
    /// utility panel would otherwise win over the window being worked in.
    static func preferredWindow(in windows: [CandidateWindow]) -> CGRect? {
        let regular = windows.filter { $0.layer == 0 }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let active = NSWorkspace.shared.frontmostApplication?.processIdentifier, active != ownPID,
           let match = regular.first(where: { $0.pid == active }) {
            return match.frame
        }
        return regular.first?.frame
    }

    fileprivate func finish(globalRect: CGRect, action: ShotAction) {
        if action == .ocr {
            recognizeText(globalRect: globalRect)
            return
        }
        dismiss()
        guard let cg = ScreenshotCapture.crop(globalRect: globalRect, from: frozen) else { return }
        let size = NSSize(width: globalRect.width, height: globalRect.height)
        let image = NSImage(cgImage: cg, size: size)
        switch action {
        case .copy:
            ScreenshotFileIO.handleScreenshotCopy(image: image, forceClipboard: true)
            ScreenshotCopyToast.shared.show()
        case .save:
            ScreenshotFileIO.save(image: image, suggestedName: ScreenshotFileIO.defaultName())
        case .pin:
            PinWindowController.shared.pin(image: image, at: globalRect)
        case .edit:
            ScreenshotEditorController.shared.present(image: image)
        case .scrolling:
            ScrollingCaptureController.shared.start(globalRect: globalRect)
        case .ocr, .cancel:
            break
        }
    }

    private func recognizeText(globalRect: CGRect) {
        guard ocrTask == nil,
              let image = ScreenshotCapture.crop(globalRect: globalRect, from: frozen) else { return }
        OCRResultController.shared.showLoading { [weak self] in
            self?.ocrTask?.cancel()
            self?.ocrTask = nil
            for case let window as ShotOverlayWindow in self?.windows ?? [] {
                window.shotView.prepareForReselection()
            }
            self?.windows.first(where: { $0.screen?.frame.intersects(globalRect) == true })?.makeKeyAndOrderFront(nil)
        }
        ocrTask = Task { [weak self] in
            do {
                let text = try await ScreenshotOCR.recognize(image)
                guard !Task.isCancelled, let self else { return }
                self.ocrTask = nil
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.dismiss()
                }
                OCRResultController.shared.showResult(text)
            } catch {
                guard !Task.isCancelled else { return }
                self?.ocrTask = nil
                OCRResultController.shared.showError(error)
            }
        }
    }

    fileprivate func finishEdited(image: NSImage, action: ShotAction, globalRect: CGRect? = nil) {
        dismiss()
        switch action {
        case .copy:
            ScreenshotFileIO.handleScreenshotCopy(image: image, forceClipboard: true)
            ScreenshotCopyToast.shared.show()
        case .save:
            ScreenshotFileIO.save(image: image, suggestedName: ScreenshotFileIO.defaultName())
        case .pin:
            PinWindowController.shared.pin(image: image, at: globalRect)
        default:
            break
        }
    }

    fileprivate func cancel() { dismiss() }
}

enum ShotAction {
    case copy, save, edit, pin, scrolling, ocr, cancel
}

// MARK: - Window

private final class ShotOverlayWindow: NSWindow {
    weak var overlayDelegate: ScreenshotOverlayController?
    private(set) var shotView: ShotOverlayView!

    init(screen: NSScreen, frozen: ScreenshotCapture.FrozenDisplay, scrolling: Bool) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        setFrame(screen.frame, display: true)
        isOpaque = false
        backgroundColor = .clear
        level = .screenSaver
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let view = ShotOverlayView(frozen: frozen, scrolling: scrolling)
        view.frame = NSRect(origin: .zero, size: screen.frame.size)
        view.screenGlobalFrame = screen.frame
        view.onAction = { [weak self] rect, action in
            if action == .cancel { self?.overlayDelegate?.cancel() }
            else { self?.overlayDelegate?.finish(globalRect: rect, action: action) }
        }
        view.onEditedAction = { [weak self, weak view] image, action in
            self?.overlayDelegate?.finishEdited(image: image, action: action,
                                                globalRect: view?.selectionGlobalRect)
        }
        shotView = view
        contentView = view
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if shotView.handleDoubleClick(event, forward: { super.sendEvent($0) }) { return }
        super.sendEvent(event)
    }
}

// MARK: - View

final class ShotOverlayView: NSView {
    // The overlay is opened by a global hotkey while another app is active.
    // Accept the activating click so its mouse-down can start the first drag.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var screenGlobalFrame: CGRect = .zero
    var onAction: ((CGRect, ShotAction) -> Void)?
    var onEditedAction: ((NSImage, ShotAction) -> Void)?
    var onClaimAutoSelection: ((ShotOverlayView) -> Void)?
    var hasSelectionInSession: (() -> Bool)?
    var onCopySelectionInSession: (() -> Void)?
    var onSelectionStateChanged: (() -> Void)?
    var hasLockedSelection: Bool { locked && hasSelection }
    /// The locked selection in global Cocoa coordinates (pins open over it).
    var selectionGlobalRect: CGRect? {
        guard hasLockedSelection else { return nil }
        return currentRect.integral.offsetBy(dx: screenGlobalFrame.origin.x, dy: screenGlobalFrame.origin.y)
    }

    private let frozen: ScreenshotCapture.FrozenDisplay
    private let scrollingMode: Bool
    private var backgroundImage: NSImage?
    private var candidateFrames: [CGRect] = []
    private var preferredFrame: CGRect?

    private var startPoint: CGPoint?
    private var dragHit: ShotSelectionHit = .none
    private var dragStartRect: CGRect = .zero
    private var dragging = false
    private var pendingDoubleClick: NSEvent?
    private var sawFirstClick = false
    private var shapesBeforeFirstClick: Int?
    private var currentRect: CGRect = .zero
    private var hasSelection = false
    /// Auto/hover selection is only a visual suggestion. Moving and resizing
    /// become available after the user completes a click or drag and releases.
    private var selectionCommitted = false
    /// While true the highlight follows the window under the cursor; a manual
    /// drag switches it off until the next bare click.
    private var hoverActive = true
    /// A locked selection shows the toolbar; a hover highlight does not.
    private var locked = false
    private var mouse: CGPoint = .zero
    private var toolbar: ShotToolbarView?
    /// Where the user dragged the toolbar to; nil = automatic placement.
    private var toolbarUserOrigin: NSPoint?
    /// In-place annotation (iShot 截屏编辑): the editor canvas covers the
    /// frozen screen as soon as the selection locks; the merged toolbar below
    /// the selection offers tools, a colour picker and the finish actions.
    private var editorView: AnnotationEditorView?

    init(frozen: ScreenshotCapture.FrozenDisplay, scrolling: Bool) {
        self.frozen = frozen
        self.scrollingMode = scrolling
        super.init(frame: .zero)
        let t = NSTrackingArea(rect: .zero,
                               options: [.mouseMoved, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        ShotSelectionCursor.cursor.set()
    }

    override func resetCursorRects() {
        guard locked, hasSelection else {
            addCursorRect(bounds, cursor: hasSelectionInSession?() == true
                          ? ShotSelectionCursor.outsideCursor : ShotSelectionCursor.cursor)
            return
        }
        addCursorRect(bounds, cursor: ShotSelectionCursor.outsideCursor)
        // The resize hit area belongs to the crop, including the few pixels
        // outside its visible border. It must not advertise an exit gesture.
        addCursorRect(currentRect.insetBy(dx: -ShotSelectionGeometry.hitSlop,
                                         dy: -ShotSelectionGeometry.hitSlop).intersection(bounds),
                      cursor: selectionCommitted ? .arrow : ShotSelectionCursor.cursor)
        guard selectionCommitted else { return }
        let slop = ShotSelectionGeometry.hitSlop
        addCursorRect(CGRect(x: currentRect.minX + slop, y: currentRect.maxY - slop,
                             width: max(0, currentRect.width - slop * 2), height: slop * 2),
                      cursor: .resizeUpDown)
        addCursorRect(CGRect(x: currentRect.minX + slop, y: currentRect.minY - slop,
                             width: max(0, currentRect.width - slop * 2), height: slop * 2),
                      cursor: .resizeUpDown)
        addCursorRect(CGRect(x: currentRect.maxX - slop, y: currentRect.minY + slop,
                             width: slop * 2, height: max(0, currentRect.height - slop * 2)),
                      cursor: .resizeLeftRight)
        addCursorRect(CGRect(x: currentRect.minX - slop, y: currentRect.minY + slop,
                             width: slop * 2, height: max(0, currentRect.height - slop * 2)),
                      cursor: .resizeLeftRight)
        for handle in ShotSelectionHandle.allCases {
            let p = ShotSelectionGeometry.handlePoint(handle, in: currentRect)
            let hitRect = CGRect(x: p.x - ShotSelectionGeometry.hitSlop,
                                 y: p.y - ShotSelectionGeometry.hitSlop,
                                 width: ShotSelectionGeometry.hitSlop * 2,
                                 height: ShotSelectionGeometry.hitSlop * 2)
            addCursorRect(hitRect, cursor: cursor(for: .resize(handle)))
        }
    }

    // MARK: Window auto-matching

    func setCandidateWindows(_ frames: [CGRect], preferred: CGRect?) {
        candidateFrames = frames
        preferredFrame = preferred
    }

    /// Suggests the frontmost window when its centre lands on this display.
    /// Honours the "自动匹配最前窗口" setting. The suggestion is unlocked, like
    /// a hover highlight: moving the mouse over another window re-targets it,
    /// a click (or Enter) takes it, and the toolbar appears once it's locked.
    func offerFrontmostWindow() {
        guard RecordingController.shared.autoSelectFrontWindow else { return }
        guard let first = preferredFrame else { return }
        let local = CGPoint(x: first.midX - screenGlobalFrame.origin.x,
                            y: first.midY - screenGlobalFrame.origin.y)
        guard bounds.contains(local) else { return }
        adoptAutoSelection(globalRect: first, lock: false)
    }

    func adoptAutoSelection(globalRect: CGRect, lock: Bool) {
        let local = globalRect
            .offsetBy(dx: -screenGlobalFrame.origin.x, dy: -screenGlobalFrame.origin.y)
            .intersection(bounds).integral
        guard local.width >= 8, local.height >= 8 else { return }
        guard local != currentRect || !hasSelection else { return }
        currentRect = local
        hasSelection = true
        locked = lock
        selectionCommitted = false
        onClaimAutoSelection?(self)
        layoutToolbar()
        invalidateSelectionCursors()
        onSelectionStateChanged?()
        needsDisplay = true
    }

    /// Called on the *other* displays' views when this session's highlight
    /// moves here, so only one window highlight exists at a time.
    func clearAutoSelection() {
        guard hoverActive, hasSelection, startPoint == nil, editorView == nil else { return }
        hasSelection = false
        locked = false
        selectionCommitted = false
        currentRect = .zero
        toolbar?.isHidden = true
        invalidateSelectionCursors()
        onSelectionStateChanged?()
        needsDisplay = true
    }

    private func globalPoint(_ local: CGPoint) -> CGPoint {
        CGPoint(x: screenGlobalFrame.origin.x + local.x,
                y: screenGlobalFrame.origin.y + local.y)
    }

    // MARK: Mouse

    /// Intercept completion before text fields or annotation tools consume the
    /// second click. If it turns into a drag, replay its press to the normal
    /// responder so drawing, moving and resizing keep their usual behavior.
    func handleDoubleClick(_ event: NSEvent, forward: (NSEvent) -> Void) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        switch event.type {
        case .leftMouseDown:
            pendingDoubleClick = nil
            if event.clickCount == 1 {
                sawFirstClick = true
                shapesBeforeFirstClick = isCopyCompletionPoint(point) ? editorView?.shapes.count : nil
            }
            guard event.clickCount >= 2, sawFirstClick, isCopyCompletionPoint(point) else { return false }
            pendingDoubleClick = event
            return true
        case .leftMouseDragged, .leftMouseUp:
            guard let press = pendingDoubleClick else { return false }
            let start = convert(press.locationInWindow, from: nil)
            let moved = abs(point.x - start.x) > 4 || abs(point.y - start.y) > 4
            if moved || !isCopyCompletionPoint(point) {
                pendingDoubleClick = nil
                shapesBeforeFirstClick = nil
                forward(press)
                return false
            }
            if event.type == .leftMouseUp {
                pendingDoubleClick = nil
                sawFirstClick = false
                if let count = shapesBeforeFirstClick {
                    editorView?.discardEmptyMarker(addedAfter: count)
                }
                shapesBeforeFirstClick = nil
                if hasLockedSelection { copySelectionAndExit() }
                else { onCopySelectionInSession?() }
            }
            return true
        default:
            return false
        }
    }

    private func isCopyCompletionPoint(_ point: CGPoint) -> Bool {
        if let toolbar, !toolbar.isHidden, toolbar.frame.contains(point) { return false }
        // Double-clicking a committed text or marker caption edits it again.
        if let editorView, editorView.isEditableAnnotation(at: editorView.convert(point, from: self)) {
            return false
        }
        if isOutsideSelection(at: point) { return true }
        return hasLockedSelection && ShotSelectionGeometry.hitTest(point, in: currentRect) == .move
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let tb = toolbar, !tb.isHidden, tb.frame.contains(p) { return }
        mouse = clampedToBounds(p)
        startPoint = mouse
        dragHit = (locked && hasSelection && selectionCommitted)
            ? ShotSelectionGeometry.hitTest(mouse, in: currentRect)
            : .none
        dragStartRect = currentRect
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = startPoint else { return }
        let p = clampedToBounds(convert(event.locationInWindow, from: nil))
        mouse = p
        // A blank-space click can include a little pointer movement. Keep the
        // existing selection and annotations until a usable new crop exists.
        if dragHit == .none,
           (abs(p.x - start.x) < ShotSelectionGeometry.minimumSize ||
            abs(p.y - start.y) < ShotSelectionGeometry.minimumSize) { return }
        // While a tool is active the crop is fixed (resize via its edges); a
        // stray drag on the backdrop must not start a new region and throw
        // the drawings away.
        if dragHit == .none, isEditing { return }
        if !dragging {
            guard abs(p.x - start.x) > 4 || abs(p.y - start.y) > 4 else { return }
            dragging = true
            hoverActive = false
            locked = false
            if dragHit == .none {
                selectionCommitted = false
                discardEditor()      // a fresh region means fresh annotations
            }
            toolbar?.isHidden = true
            onSelectionStateChanged?()
        }
        hasSelection = true
        let delta = CGPoint(x: p.x - start.x, y: p.y - start.y)
        switch dragHit {
        case .move:
            currentRect = ShotSelectionGeometry.moved(dragStartRect, delta: delta, within: bounds)
            NSCursor.closedHand.set()
        case .resize(let handle):
            currentRect = ShotSelectionGeometry.resized(dragStartRect, handle: handle,
                                                        delta: delta, within: bounds)
            cursor(for: dragHit).set()
        case .none:
            currentRect = CGRect(x: min(start.x, p.x), y: min(start.y, p.y),
                                 width: abs(p.x - start.x), height: abs(p.y - start.y))
        }
        if let editorView { updateEditorCrop(for: editorView) }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let p = clampedToBounds(convert(event.locationInWindow, from: nil))
        mouse = p
        let wasDragging = dragging
        let completedHit = dragHit
        startPoint = nil
        dragging = false
        dragHit = .none
        if !wasDragging, !hasLockedSelection, isOutsideSelection(at: p) {
            // A selection on another display stays active after this click.
            cursor(at: p).set()
            return
        }
        if !wasDragging {
            // Once editing starts, bare clicks anywhere keep that selection.
            // Reselection requires a deliberate drag. Double-clicks on the
            // crop or backdrop copy; resize edges and controls keep their jobs.
            if (locked && hasSelection) || completedHit != .none || (hasSelection && currentRect.contains(p)) {
                hoverActive = false
                locked = true
                selectionCommitted = true
            } else if RecordingController.shared.hoverFramesWindows,
                      let hit = candidateFrames.first(where: { $0.contains(globalPoint(p)) }) {
                discardEditor()
                adoptAutoSelection(globalRect: hit, lock: true)
                selectionCommitted = true
            } else {
                hasSelection = false
                locked = false
                selectionCommitted = false
                discardEditor()
                onClaimAutoSelection?(self)
            }
        } else {
            locked = hasSelection && currentRect.width >= 8 && currentRect.height >= 8
            selectionCommitted = locked
        }
        layoutToolbar()
        invalidateSelectionCursors()
        onSelectionStateChanged?()
        cursor(at: mouse).set()
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        mouse = clampedToBounds(convert(event.locationInWindow, from: nil))
        // Let the editor's own cursor regions handle tools and editable text.
        if editorView?.hitTest(mouse) == nil {
            cursor(at: mouse).set()
        }
        // Hover window-framing can be turned off in Settings → 截图. Once the
        // annotation editor is attached the region stays put (iShot-style).
        if editorView == nil, !locked, hoverActive, startPoint == nil,
           hasSelectionInSession?() != true,
           RecordingController.shared.hoverFramesWindows {
            let g = globalPoint(mouse)
            if let hit = candidateFrames.first(where: { $0.contains(g) }) {
                adoptAutoSelection(globalRect: hit, lock: false)
            } else if hasSelection {
                hasSelection = false
                locked = false
                toolbar?.isHidden = true
            }
        }
        needsDisplay = true
    }

    private func cursor(for hit: ShotSelectionHit) -> NSCursor {
        switch hit {
        case .move: return .arrow
        case .resize(.north), .resize(.south): return .resizeUpDown
        case .resize(.east), .resize(.west): return .resizeLeftRight
        case .resize(.northWest), .resize(.southEast): return ShotSelectionCursor.resizeNorthWestSouthEast
        case .resize(.northEast), .resize(.southWest): return ShotSelectionCursor.resizeNorthEastSouthWest
        case .none: return ShotSelectionCursor.cursor
        }
    }

    private func isOutsideSelection(at point: CGPoint) -> Bool {
        guard hasLockedSelection || hasSelectionInSession?() == true else { return false }
        if let toolbar, !toolbar.isHidden, toolbar.frame.contains(point) { return false }
        guard hasLockedSelection else { return true }
        return ShotSelectionGeometry.hitTest(point, in: currentRect) == .none
    }

    /// An annotation tool is active: the selection is being edited. (With
    /// no tool picked, a deliberate drag on the backdrop still reselects.)
    private var isEditing: Bool {
        hasLockedSelection && editorView?.currentTool != nil
    }

    /// Picking a tool (or any toolbar action) confirms the region like a click
    /// inside it: handles show and the selection cursor turns into a pointer.
    private func commitSelection() {
        guard hasLockedSelection, !selectionCommitted else { return }
        hoverActive = false
        selectionCommitted = true
        invalidateSelectionCursors()
        onSelectionStateChanged?()
        needsDisplay = true
    }

    func invalidateSelectionCursors() {
        window?.invalidateCursorRects(for: self)
        if let editorView { window?.invalidateCursorRects(for: editorView) }
    }

    func cursor(at point: CGPoint) -> NSCursor {
        if let toolbar, !toolbar.isHidden, toolbar.frame.contains(point) {
            return toolbar.isGrip(at: convert(point, to: toolbar)) ? .openHand : .arrow
        }
        if isOutsideSelection(at: point) { return ShotSelectionCursor.outsideCursor }
        guard locked, hasSelection else { return ShotSelectionCursor.cursor }
        let hit = ShotSelectionGeometry.hitTest(point, in: currentRect)
        if hit == .move, editorView?.currentTool != nil { return .crosshair }
        return selectionCommitted ? cursor(for: hit) : ShotSelectionCursor.cursor
    }

    override func rightMouseDown(with event: NSEvent) {
        // Right-click can leave a drawing tool, but never close the screenshot.
        editorView?.currentTool = nil
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if let editorView {
            // Keys the canvas didn't take (no tool active): undo/redo, and
            // number keys that pick a tool.
            if mods.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" {
                if mods.contains(.shift) { editorView.redo() } else { editorView.undo() }
                return
            }
            if editorView.selectTool(for: event) { return }
        }
        if (123...126).contains(Int(event.keyCode)), hasLockedSelection {
            nudgeSelection(event)
            return
        }
        switch event.keyCode {
        case 53: onAction?(.zero, .cancel)   // Esc
        case 36, 76: confirm(scrollingMode ? .scrolling : .copy)   // Enter
        case 49: confirm(.save)              // Space → save (iShot)
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "s" where !scrollingMode: confirm(.scrolling)   // S → 长截图
            case "t": confirm(.pin)                              // T → 贴图
            case "r": copyColorAtMouse(hex: false)               // R → copy RGB
            case "h": copyColorAtMouse(hex: true)                // H → copy HEX
            default: super.keyDown(with: event)
            }
        }
    }

    /// Arrow keys move the locked selection by 1 px (⇧: 10 px); with ⌥ they
    /// resize it from the bottom-right (→/↓ grow, ←/↑ shrink).
    private func nudgeSelection(_ event: NSEvent) {
        let mods = event.modifierFlags
        let step: CGFloat = mods.contains(.shift) ? 10 : 1
        let resize = mods.contains(.option)
        let minSide = ShotSelectionGeometry.minimumSize
        var r = currentRect
        switch event.keyCode {
        case 123: if resize { r.size.width = max(minSide, r.width - step) } else { r.origin.x -= step }
        case 124: if resize { r.size.width += step } else { r.origin.x += step }
        case 125:                                   // ↓ (view is y-up)
            if resize { r.origin.y -= step; r.size.height += step } else { r.origin.y -= step }
        case 126:                                   // ↑
            if resize {
                let h = max(minSide, r.height - step)
                r.origin.y += r.height - h
                r.size.height = h
            } else {
                r.origin.y += step
            }
        default: return
        }
        if resize {
            r = r.intersection(bounds)
            guard r.width >= minSide, r.height >= minSide else { return }
        } else {
            r.origin.x = max(0, min(bounds.width - r.width, r.origin.x))
            r.origin.y = max(0, min(bounds.height - r.height, r.origin.y))
        }
        guard r != currentRect else { return }
        currentRect = r
        commitSelection()
        if let editorView { updateEditorCrop(for: editorView) }
        layoutToolbar()
        invalidateSelectionCursors()
        needsDisplay = true
    }

    /// The frozen pixel under a view point, as 8-bit RGB.
    private func pixelColor(at p: CGPoint) -> (r: UInt8, g: UInt8, b: UInt8)? {
        let scale = frozen.scale
        let px = Int((p.x * scale).rounded(.down))
        let py = Int(((bounds.height - p.y) * scale).rounded(.down))
        guard let data = frozen.image.dataProvider?.data,
              let base = CFDataGetBytePtr(data),
              px >= 0, px < frozen.image.width, py >= 0, py < frozen.image.height else { return nil }
        let off = py * frozen.image.bytesPerRow + px * 4
        return (base[off + 2], base[off + 1], base[off])
    }

    /// Samples the frozen pixel under the cursor and copies it to the clipboard.
    private func copyColorAtMouse(hex: Bool) {
        guard let c = pixelColor(at: mouse) else { return }
        let (r, g, b) = (c.r, c.g, c.b)
        let str = hex ? String(format: "#%02X%02X%02X", r, g, b)
                      : String(format: "rgb(%d, %d, %d)", r, g, b)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(str, forType: .string)
        NSSound(named: "Tink")?.play()
    }

    private func clampedToBounds(_ p: CGPoint) -> CGPoint {
        CGPoint(x: max(0, min(bounds.width, p.x)), y: max(0, min(bounds.height, p.y)))
    }

    func copySelectionAndExit() {
        guard hasLockedSelection else { return }
        confirm(.copy)
    }

    private func confirm(_ action: ShotAction) {
        if action == .cancel {
            onAction?(.zero, .cancel)
            return
        }
        if action == .copy || action == .save || action == .pin {
            // Text can still be in the inline input field when the user
            // double-clicks to finish. Commit it before deciding how to export.
            editorView?.commitTextField()
        }
        // Annotated shots export through the editor so drawings are baked in.
        if action != .scrolling, action != .ocr, let editor = editorView, !editor.shapes.isEmpty {
            onEditedAction?(editor.flattenedImage(), action)
            return
        }
        let rect = (hasSelection && currentRect.width >= 8 && currentRect.height >= 8)
            ? currentRect.integral : bounds
        let global = CGRect(x: screenGlobalFrame.origin.x + rect.origin.x,
                            y: screenGlobalFrame.origin.y + rect.origin.y,
                            width: rect.width, height: rect.height)
        onAction?(global, action)
    }

    // MARK: Toolbar

    private func layoutToolbar() {
        // Never show the bar mid-drag: while the mouse is down shaping a new
        // region the canvas belongs to the selection gesture alone.
        guard locked, hasSelection, !dragging, startPoint == nil,
              currentRect.width >= 8, currentRect.height >= 8 else {
            toolbar?.isHidden = true
            return
        }
        if !scrollingMode { ensureEditor() }
        if toolbar == nil {
            let tb = ShotToolbarView(editor: editorView, scrollingMode: scrollingMode,
                                     movable: true) { [weak self] action in
                self?.commitSelection()
                self?.confirm(action)
            }
            tb.onMoved = { [weak self] origin in
                self?.toolbarUserOrigin = origin
                self?.window?.invalidateCursorRects(for: tb)
            }
            addSubview(tb)
            toolbar = tb
        }
        let size = toolbar!.fittingSize
        let margin: CGFloat = 12
        var origin: NSPoint
        if let placed = toolbarUserOrigin {
            origin = placed
        } else {
            // Below the selection; above it when there's no room; inside its
            // bottom edge only when neither fits (e.g. a full-screen shot) —
            // then the grip lets the user drag the bar out of the way.
            var y = currentRect.minY - size.height - margin
            if y < margin {
                let above = currentRect.maxY + margin
                y = above + size.height <= bounds.height - margin ? above : currentRect.minY + margin
            }
            origin = NSPoint(x: currentRect.maxX - size.width, y: y)
        }
        origin.x = max(margin, min(origin.x, bounds.width - size.width - margin))
        origin.y = max(margin, min(origin.y, bounds.height - size.height - margin))
        toolbar!.frame = NSRect(origin: origin, size: size)
        toolbar!.isHidden = false
    }

    // MARK: In-place annotation editor

    /// Attaches the annotation canvas (transparent, covering the frozen
    /// screen) and points its export crop at the current selection.
    private func ensureEditor() {
        if let editor = editorView {
            updateEditorCrop(for: editor)
            return
        }
        let image = backgroundImage ?? NSImage(cgImage: frozen.image, size: bounds.size)
        let editor = AnnotationEditorView(image: image)
        editor.drawsBaseImage = false
        editor.frame = bounds
        updateEditorCrop(for: editor)
        editor.onFinished = { [weak self] result in
            guard let self else { return }
            switch result {
            case .cancelled:
                self.onAction?(.zero, .cancel)
            case .copy(let img):
                self.onEditedAction?(img, .copy)
            case .save(let img):
                self.onEditedAction?(img, .save)
            case .pin(let img):
                self.onEditedAction?(img, .pin)
            }
        }
        editor.onToolChanged = { [weak self] tool in
            guard let self else { return }
            self.toolbar?.highlightTool(tool)
            if tool != nil { self.commitSelection() }
            // Tool deselected (right-click / clicking the active tool) → keys return to
            // the overlay so Enter / Space / colour-copy shortcuts work again.
            if tool == nil { self.window?.makeFirstResponder(self) }
        }
        addSubview(editor)
        editorView = editor
        // The editor keeps first responder while attached: Esc cancels the
        // screenshot; unhandled keys (R/H/S…) bubble up the
        // responder chain to the overlay. Losing responder entirely was why
        // Esc went dead after committing a text/caption field.
        window?.makeFirstResponder(editor)
    }

    /// The editor view is flipped (top-left origin); convert the selection.
    private func updateEditorCrop(for editor: AnnotationEditorView) {
        editor.cropRect = CGRect(x: currentRect.minX, y: bounds.height - currentRect.maxY,
                                 width: currentRect.width, height: currentRect.height)
    }

    func prepareForReselection() {
        editorView?.currentTool = nil
        window?.makeFirstResponder(self)
    }

    private func discardEditor() {
        editorView?.removeFromSuperview()
        editorView = nil
        toolbar?.removeFromSuperview()
        toolbar = nil
        toolbarUserOrigin = nil
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        // Frozen screen background.
        if backgroundImage == nil {
            backgroundImage = NSImage(cgImage: frozen.image, size: bounds.size)
        }
        backgroundImage?.draw(in: bounds)

        let dim = NSColor.black.withAlphaComponent(0.35)
        if hasSelection, currentRect.width > 0, currentRect.height > 0 {
            // Dim only the outside. Clearing the selection would punch a
            // transparent hole through the frozen image into the live desktop.
            let mask = NSBezierPath(rect: bounds)
            mask.append(NSBezierPath(rect: currentRect))
            mask.windingRule = .evenOdd
            dim.setFill()
            mask.fill()

            NSColor.white.setStroke()
            let border = NSBezierPath(rect: currentRect)
            border.lineWidth = 1.5
            border.stroke()
            if locked, selectionCommitted { drawSelectionHandles(for: currentRect) }
            drawDimensions(for: currentRect)
        } else {
            dim.setFill()
            bounds.fill()
            drawHint()
        }

        // Guide lines help while choosing a region only; once the selection
        // locks the screen is in editing state and the crosshair goes away.
        if !hasLockedSelection {
            drawGuideLines(at: mouse)
        }
        // Magnifier while choosing a region or dragging one of its edges.
        var resizing = false
        if dragging, case .resize = dragHit { resizing = true }
        if !hasLockedSelection || resizing {
            drawLoupe(at: mouse)
        }
    }

    /// Pixel magnifier beside the cursor (iShot 放大镜): 15×15 frozen pixels
    /// at 8×, the cursor pixel outlined, plus its position and colour — the
    /// colour R / H copy.
    private func drawLoupe(at p: CGPoint) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let cells = 15, half = 7
        let zoom: CGFloat = 8
        let side = CGFloat(cells) * zoom
        let infoH: CGFloat = 42
        let scale = frozen.scale
        let cx = Int((p.x * scale).rounded(.down))
        let cy = Int(((bounds.height - p.y) * scale).rounded(.down))
        let src = CGRect(x: cx - half, y: cy - half, width: cells, height: cells)
        let clipped = src.intersection(CGRect(x: 0, y: 0, width: frozen.image.width, height: frozen.image.height))
        guard !clipped.isEmpty, let piece = frozen.image.cropping(to: clipped) else { return }

        // Below-right of the cursor; flipped to stay on this display.
        var origin = CGPoint(x: p.x + 22, y: p.y - 22 - side - infoH)
        if origin.x + side > bounds.maxX - 4 { origin.x = p.x - 22 - side }
        if origin.y < 4 { origin.y = p.y + 22 }
        let box = CGRect(x: origin.x, y: origin.y + infoH, width: side, height: side)

        ctx.saveGState()
        NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).addClip()
        NSColor.black.setFill()
        box.fill()
        ctx.interpolationQuality = .none
        // Image rows run top-down; this view is y-up.
        let dest = CGRect(x: box.minX + (clipped.minX - src.minX) * zoom,
                          y: box.maxY - (clipped.minY - src.minY) * zoom - clipped.height * zoom,
                          width: clipped.width * zoom, height: clipped.height * zoom)
        ctx.draw(piece, in: dest)
        let centre = CGRect(x: box.minX + CGFloat(half) * zoom, y: box.maxY - CGFloat(half + 1) * zoom,
                            width: zoom, height: zoom)
        NSColor.systemBlue.withAlphaComponent(0.25).setFill()
        CGRect(x: box.minX, y: centre.minY, width: side, height: zoom).fill()
        CGRect(x: centre.minX, y: box.minY, width: zoom, height: side).fill()
        ctx.restoreGState()
        NSColor.white.setStroke()
        let cell = NSBezierPath(rect: centre)
        cell.lineWidth = 1
        cell.stroke()
        let frame = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
        frame.lineWidth = 1.5
        frame.stroke()

        let info = CGRect(x: box.minX, y: origin.y, width: side, height: infoH - 4)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: info, xRadius: 6, yRadius: 6).fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        ("\(cx), \(cy)" as NSString).draw(at: NSPoint(x: info.minX + 8, y: info.maxY - 18), withAttributes: attrs)
        if let c = pixelColor(at: p) {
            let (r, g, b) = (c.r, c.g, c.b)
            let swatch = CGRect(x: info.minX + 8, y: info.minY + 5, width: 12, height: 12)
            NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1).setFill()
            swatch.fill()
            NSColor.white.withAlphaComponent(0.7).setStroke()
            NSBezierPath(rect: swatch).stroke()
            (String(format: "#%02X%02X%02X", r, g, b) as NSString)
                .draw(at: NSPoint(x: swatch.maxX + 6, y: info.minY + 3), withAttributes: attrs)
        }
    }

    /// Full-screen crosshair guide lines through the cursor (iShot 辅助十字线).
    private func drawGuideLines(at p: CGPoint) {
        NSColor.white.withAlphaComponent(0.45).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 0.5
        path.move(to: NSPoint(x: 0, y: p.y))
        path.line(to: NSPoint(x: bounds.width, y: p.y))
        path.move(to: NSPoint(x: p.x, y: 0))
        path.line(to: NSPoint(x: p.x, y: bounds.height))
        path.stroke()
    }

    private func drawDimensions(for r: CGRect) {
        let text = "\(Int(r.width * frozen.scale)) × \(Int(r.height * frozen.scale))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let pad: CGFloat = 6
        var y = r.maxY + 6
        if y + size.height + pad > bounds.height - 4 { y = r.maxY - size.height - pad - 6 }
        let box = NSRect(x: r.minX, y: y, width: size.width + pad * 2, height: size.height + pad)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        (text as NSString).draw(at: NSPoint(x: box.minX + pad, y: box.minY + pad / 2), withAttributes: attrs)
    }

    private func drawSelectionHandles(for rect: CGRect) {
        for handle in ShotSelectionHandle.allCases {
            let point = ShotSelectionGeometry.handlePoint(handle, in: rect)
            let knob = CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)
            NSColor.systemBlue.setFill()
            NSColor.white.setStroke()
            let path = NSBezierPath(roundedRect: knob, xRadius: 1.5, yRadius: 1.5)
            path.lineWidth = 1
            path.fill()
            path.stroke()
        }
    }

    private func drawHint() {
        let text = scrollingMode
            ? L10n.tr("Click a window or drag the scrolling area · Enter starts · Esc cancels",
                      "点击窗口或拖拽框选滚动区域 · 回车开始 · Esc 取消")
            : L10n.tr("Click a window or drag an area · Enter copies · Esc cancels",
                      "点击窗口或拖拽框选 · 回车复制 · Esc 取消")
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let p = NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY)
        let box = NSRect(x: p.x - 14, y: p.y - 10, width: size.width + 28, height: size.height + 20)
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        (text as NSString).draw(at: p, withAttributes: attrs)
    }
}

// MARK: - Toolbar

/// Floating frosted-glass bar shown once a selection locks: annotation tools,
/// a compact colour picker up front (iShot-style — no separate "annotate"
/// step), then undo, mode actions and the finish buttons. Scrolling mode
/// keeps a minimal variant since annotations don't apply to a live capture.
final class ShotToolbarView: NSView {
    private let contentSize: NSSize
    override var fittingSize: NSSize { contentSize }
    private var toolButtons: [ShapeTool: NSButton] = [:]

    /// `captureActions` adds the buttons that only make sense on a live
    /// selection (scrolling capture, OCR); the standalone editor window omits
    /// them. `saveTip` overrides the save button's tooltip (e.g. Update Pin).
    /// Called with the new origin (superview coords) after the user drags a
    /// `movable` toolbar.
    var onMoved: ((NSPoint) -> Void)?
    private let movable: Bool
    private var grip: ToolbarGripView?
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?

    init(editor: AnnotationEditorView?, scrollingMode: Bool, captureActions: Bool = true,
         saveTip: String? = nil, movable: Bool = false, onAction: @escaping (ShotAction) -> Void) {
        func iconButton(_ symbol: String, _ tip: String, tinted tint: NSColor = .labelColor,
                        _ handler: @escaping () -> Void) -> NSButton {
            let b = OverlayHandlerButton(handler: handler)
            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
                .withSymbolConfiguration(config)
            b.tipText = tip
            b.setAccessibilityLabel(tip)
            b.imageScaling = .scaleNone
            b.isBordered = false
            b.contentTintColor = tint
            b.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                b.widthAnchor.constraint(equalToConstant: 34),
                b.heightAnchor.constraint(equalToConstant: 38)
            ])
            return b
        }
        func separator() -> NSView {
            let v = NSView()
            v.wantsLayer = true
            v.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.22).cgColor
            v.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                v.widthAnchor.constraint(equalToConstant: 1),
                v.heightAnchor.constraint(equalToConstant: 22)
            ])
            return v
        }

        var views: [NSView] = []
        if scrollingMode || editor == nil {
            views = [
                iconButton("play.fill", L10n.tr("Start scrolling capture (Enter)", "开始滚动截图 (Enter)")) { onAction(.scrolling) },
                separator(),
                iconButton("doc.on.doc.fill", L10n.tr("Copy to clipboard (Enter)", "复制到剪贴板 (Enter)")) { onAction(.copy) },
                iconButton("tray.and.arrow.down.fill", L10n.tr("Save… (Space)", "保存… (空格)")) { onAction(.save) },
                separator(),
                iconButton("xmark", L10n.tr("Cancel (Esc)", "取消 (Esc)"), tinted: .systemRed) { onAction(.cancel) }
            ]
        } else if let editor {
            // Annotation tools — clicking the active tool deselects it and
            // returns the overlay to region-selection behaviour.
            var toolBtns: [ShapeTool: NSButton] = [:]
            for tool in ShapeTool.allCases {
                let b = iconButton(tool.symbol, tool.tip) { [weak editor] in
                    guard let editor else { return }
                    editor.currentTool = (editor.currentTool == tool) ? nil : tool
                    if editor.currentTool != nil { editor.window?.makeFirstResponder(editor) }
                }
                toolBtns[tool] = b
                views.append(b)
            }
            toolButtons = toolBtns

            views.append(separator())

            views.append(ShotColorButton(editor: editor))

            views.append(separator())
            views.append(iconButton("arrow.uturn.left", L10n.tr("Undo (⌘Z)", "撤销 (⌘Z)")) { [weak editor] in editor?.undo() })
            views.append(iconButton("arrow.uturn.right", L10n.tr("Redo (⇧⌘Z)", "重做 (⇧⌘Z)")) { [weak editor] in editor?.redo() })

            views.append(separator())
            if captureActions {
                views.append(iconButton("rectangle.expand.vertical", L10n.tr("Scrolling screenshot (S)", "滚动截图 (S)")) { onAction(.scrolling) })
            }
            views.append(iconButton("pin.fill", L10n.tr("Pin to screen (T)", "贴到屏幕 (T)")) { onAction(.pin) })
            if captureActions {
                let ocr = OverlayHandlerButton { onAction(.ocr) }
                ocr.title = "OCR"
                ocr.font = .systemFont(ofSize: 12, weight: .semibold)
                ocr.isBordered = false
                ocr.tipText = L10n.tr("Extract text from the original selection (OCR)", "识别选区原始文字 (OCR)")
                ocr.setAccessibilityLabel("OCR")
                ocr.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    ocr.widthAnchor.constraint(equalToConstant: 42),
                    ocr.heightAnchor.constraint(equalToConstant: 38)
                ])
                views.append(ocr)
            }

            views.append(separator())
            views.append(iconButton("tray.and.arrow.down.fill", saveTip ?? L10n.tr("Save… (Space)", "保存… (空格)")) { onAction(.save) })
            views.append(iconButton("checkmark", L10n.tr("Copy to clipboard (Enter)", "复制到剪贴板 (Enter)"), tinted: .systemGreen) { onAction(.copy) })

            views.append(separator())
            views.append(iconButton("xmark", L10n.tr("Cancel (Esc)", "取消 (Esc)"), tinted: .systemRed) { onAction(.cancel) })
        }

        // Grip at the leading edge: drag it (or any empty part of the bar) to
        // move the toolbar off the area being annotated.
        var gripView: ToolbarGripView?
        if movable {
            let g = ToolbarGripView()
            g.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                g.widthAnchor.constraint(equalToConstant: 12),
                g.heightAnchor.constraint(equalToConstant: 38)
            ])
            views.insert(g, at: 0)
            gripView = g
        }

        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 5
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false

        contentSize = stack.fittingSize
        self.movable = movable

        super.init(frame: NSRect(origin: .zero, size: contentSize))
        grip = gripView

        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.32
        layer?.shadowRadius = 14
        layer?.shadowOffset = NSSize(width: 0, height: -4)

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.masksToBounds = true
        effect.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effect)
        effect.addSubview(stack)
        NSLayoutConstraint.activate([
            effect.leadingAnchor.constraint(equalTo: leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: trailingAnchor),
            effect.topAnchor.constraint(equalTo: topAnchor),
            effect.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            stack.topAnchor.constraint(equalTo: effect.topAnchor),
            stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor)
        ])

        let border = ToolbarBorderView()
        border.layer?.cornerRadius = 14
        border.layer?.borderWidth = 0.5
        border.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        border.translatesAutoresizingMaskIntoConstraints = false
        addSubview(border)
        NSLayoutConstraint.activate([
            border.leadingAnchor.constraint(equalTo: leadingAnchor),
            border.trailingAnchor.constraint(equalTo: trailingAnchor),
            border.topAnchor.constraint(equalTo: topAnchor),
            border.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Tints the active tool's button red; nil clears the highlight.
    func highlightTool(_ tool: ShapeTool?) {
        for (t, b) in toolButtons {
            b.contentTintColor = (t == tool) ? .systemRed : .labelColor
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
        if let grip { addCursorRect(convert(grip.bounds, from: grip).insetBy(dx: -4, dy: 0), cursor: .openHand) }
    }

    /// `point` in this view's coordinates.
    func isGrip(at point: NSPoint) -> Bool {
        guard let grip else { return false }
        return convert(grip.bounds, from: grip).insetBy(dx: -4, dy: 0).contains(point)
    }

    // Clicks between buttons (and on the grip) bubble up here.
    override func mouseDown(with event: NSEvent) {
        guard movable, let superview else { return super.mouseDown(with: event) }
        dragStart = (superview.convert(event.locationInWindow, from: nil), frame.origin)
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let superview else { return }
        let p = superview.convert(event.locationInWindow, from: nil)
        let margin: CGFloat = 4
        var origin = NSPoint(x: start.origin.x + p.x - start.mouse.x,
                             y: start.origin.y + p.y - start.mouse.y)
        origin.x = max(margin, min(origin.x, superview.bounds.width - frame.width - margin))
        origin.y = max(margin, min(origin.y, superview.bounds.height - frame.height - margin))
        setFrameOrigin(origin)
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragStart else { return super.mouseUp(with: event) }
        dragStart = nil
        // A plain click on the bar keeps automatic placement.
        if frame.origin != start.origin { onMoved?(frame.origin) }
        NSCursor.openHand.set()
    }
}

/// Six-dot drag handle at the toolbar's leading edge. Never takes the click
/// itself, so the press reaches the toolbar's drag handling.
private final class ToolbarGripView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.45).setFill()
        let d: CGFloat = 3, gap: CGFloat = 3
        let x0 = bounds.midX - d - gap / 2
        let y0 = bounds.midY - (3 * d + 2 * gap) / 2
        for col in 0..<2 {
            for row in 0..<3 {
                let r = NSRect(x: x0 + CGFloat(col) * (d + gap), y: y0 + CGFloat(row) * (d + gap), width: d, height: d)
                NSBezierPath(ovalIn: r).fill()
            }
        }
    }
}

/// Draws the toolbar's hairline border without swallowing clicks.
private final class ToolbarBorderView: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class OverlayHandlerButton: NSButton {
    private let handler: () -> Void
    private var hoverArea: NSTrackingArea?
    /// Shown by `HoverTip` — not `toolTip`: system tooltips draw below the
    /// screen-saver-level overlay window and never become visible.
    var tipText: String?

    init(handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        title = ""
        target = self
        action = #selector(fire)
        wantsLayer = true
        layer?.cornerRadius = 9
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
        HoverTip.shared.schedule(tipText, for: self)
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = nil
        HoverTip.shared.hide(for: self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { HoverTip.shared.hide(for: self) }
        super.viewWillMove(toWindow: newWindow)
    }

    @objc private func fire() {
        HoverTip.shared.hide(for: self)
        handler()
    }
}

/// Hover hint bubble for toolbar buttons, drawn inside the button's own
/// window: below the toolbar, or above it when there's no room.
@MainActor
final class HoverTip {
    static let shared = HoverTip()
    private var bubble: NSView?
    private weak var owner: NSView?
    private var pending: Task<Void, Never>?

    func schedule(_ text: String?, for view: NSView) {
        hide(for: nil)
        guard let text, !text.isEmpty else { return }
        owner = view
        pending = Task { @MainActor [weak self, weak view] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let self, let view, self.owner === view else { return }
            self.show(text, for: view)
        }
    }

    /// Hides the bubble; with a view, only if that view owns it.
    func hide(for view: NSView?) {
        if let view, view !== owner { return }
        pending?.cancel()
        pending = nil
        bubble?.removeFromSuperview()
        bubble = nil
        owner = nil
    }

    private func show(_ text: String, for view: NSView) {
        guard let host = view.window?.contentView else { return }
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.sizeToFit()
        let pad = NSSize(width: 9, height: 4)
        let size = NSSize(width: label.frame.width + pad.width * 2, height: label.frame.height + pad.height * 2)
        let box = TipBubbleView(frame: NSRect(origin: .zero, size: size))
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.92).cgColor
        box.layer?.cornerRadius = 6
        box.layer?.borderWidth = 0.5
        box.layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        label.setFrameOrigin(NSPoint(x: pad.width, y: pad.height))
        box.addSubview(label)

        // Place relative to the whole toolbar (or the button when standalone).
        let anchorView = view.superview?.superview?.superview ?? view
        let bar = anchorView.convert(anchorView.bounds, to: host)
        let button = view.convert(view.bounds, to: host)
        let gap: CGFloat = 6
        var x = button.midX - size.width / 2
        x = max(4, min(host.bounds.width - size.width - 4, x))
        // Below = smaller y in a y-up host, larger y in a flipped one.
        var y: CGFloat
        if host.isFlipped {
            y = bar.maxY + gap
            if y + size.height > host.bounds.maxY - 4 { y = bar.minY - gap - size.height }
        } else {
            y = bar.minY - gap - size.height
            if y < 4 { y = bar.maxY + gap }
        }
        box.setFrameOrigin(NSPoint(x: x, y: y))
        host.addSubview(box, positioned: .above, relativeTo: nil)
        bubble = box
    }
}

/// Never takes clicks: the bubble may sit over the screenshot.
private final class TipBubbleView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A single current-colour button with a transient palette below the toolbar.
private final class ShotColorButton: NSButton {
    private weak var editor: AnnotationEditorView?
    private let palette = NSPopover()
    private var sizePicker: NSSegmentedControl!
    private var widthPicker: NSSegmentedControl!
    private let colourTip = L10n.tr("Colour, line width and text size", "颜色、线宽和字号")

    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        if !palette.isShown { HoverTip.shared.schedule(colourTip, for: self) }
    }

    override func mouseExited(with event: NSEvent) {
        HoverTip.shared.hide(for: self)
    }

    init(editor: AnnotationEditorView) {
        self.editor = editor
        super.init(frame: .zero)
        title = ""
        isBordered = false
        image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: L10n.tr("Annotation colour", "标注颜色"))?
            .withSymbolConfiguration(.init(pointSize: 19, weight: .regular))
        contentTintColor = editor.currentColor
        setAccessibilityLabel(colourTip)
        target = self
        action = #selector(togglePalette)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 34),
            heightAnchor.constraint(equalToConstant: 38)
        ])

        let colours: [(NSColor, String)] = [
            (.systemRed, L10n.tr("Red", "红色")),
            (.systemOrange, L10n.tr("Orange", "橙色")),
            (.systemYellow, L10n.tr("Yellow", "黄色")),
            (.systemGreen, L10n.tr("Green", "绿色")),
            (.systemBlue, L10n.tr("Blue", "蓝色"))
        ]
        let swatches = colours.map { colour, name in
            let button = EditSwatchButton(color: colour) { [weak self] in
                guard let self else { return }
                self.editor?.currentColor = colour
                self.contentTintColor = colour
                self.palette.performClose(nil)
                if let editor = self.editor, editor.currentTool != nil {
                    editor.window?.makeFirstResponder(editor)
                }
            }
            button.toolTip = name
            button.setAccessibilityLabel(name)
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 20),
                button.heightAnchor.constraint(equalToConstant: 20)
            ])
            return button
        }
        let colourRow = NSStackView(views: swatches)
        colourRow.orientation = .horizontal
        colourRow.spacing = 12
        sizePicker = NSSegmentedControl(labels: [L10n.tr("Small", "小"), L10n.tr("Medium", "中"), L10n.tr("Large", "大")],
                                       trackingMode: .selectOne, target: self, action: #selector(changeTextSize))
        sizePicker.setAccessibilityLabel(L10n.tr("Text size", "文字大小"))
        for (i, size) in AnnotationEditorView.textSizes.enumerated() {
            sizePicker.setToolTip("\(Int(size)) pt", forSegment: i)
        }
        widthPicker = NSSegmentedControl(labels: [L10n.tr("Thin", "细"), L10n.tr("Medium", "中"), L10n.tr("Thick", "粗")],
                                        trackingMode: .selectOne, target: self, action: #selector(changeWidth))
        widthPicker.setAccessibilityLabel(L10n.tr("Line width", "线宽"))
        syncPickers()
        let sizeLabel = NSTextField(labelWithString: L10n.tr("Text", "文字"))
        let widthLabel = NSTextField(labelWithString: L10n.tr("Line", "线宽"))
        let sizeRow = NSStackView(views: [sizeLabel, sizePicker])
        sizeRow.orientation = .horizontal
        sizeRow.spacing = 12
        let widthRow = NSStackView(views: [widthLabel, widthPicker])
        widthRow.orientation = .horizontal
        widthRow.spacing = 12
        let stack = NSStackView(views: [colourRow, widthRow, sizeRow])
        // Both labels now share an ancestor (`stack`), so the constraint is legal.
        widthLabel.widthAnchor.constraint(equalTo: sizeLabel.widthAnchor).isActive = true
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        stack.frame = NSRect(x: 0, y: 0, width: 196, height: 120)
        let controller = NSViewController()
        controller.view = stack
        palette.contentViewController = controller
        palette.contentSize = stack.frame.size
        palette.behavior = .transient
        palette.animates = false
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func changeTextSize() {
        let sizes = AnnotationEditorView.textSizes
        editor?.currentTextSize = sizes[max(0, min(sizes.count - 1, sizePicker.selectedSegment))]
        palette.performClose(nil)
    }

    @objc private func changeWidth() {
        let widths = AnnotationEditorView.widths
        editor?.currentWidth = widths[max(0, min(widths.count - 1, widthPicker.selectedSegment))]
        palette.performClose(nil)
    }

    /// Selects the segments closest to the editor's current size and width.
    private func syncPickers() {
        func nearest(_ values: [CGFloat], _ current: CGFloat) -> Int {
            values.indices.min(by: { abs(values[$0] - current) < abs(values[$1] - current) }) ?? 1
        }
        sizePicker.selectedSegment = nearest(AnnotationEditorView.textSizes, editor?.currentTextSize ?? 20)
        widthPicker.selectedSegment = nearest(AnnotationEditorView.widths, editor?.currentWidth ?? 4.5)
    }

    @objc private func togglePalette() {
        HoverTip.shared.hide(for: self)
        syncPickers()
        if palette.isShown {
            palette.performClose(nil)
        } else {
            palette.show(relativeTo: bounds, of: self, preferredEdge: .minY)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            palette.performClose(nil)
            HoverTip.shared.hide(for: self)
        }
        super.viewWillMove(toWindow: newWindow)
    }
}

/// Round colour swatch for the edit strip.
private final class EditSwatchButton: NSButton {
    private let handler: () -> Void

    init(color: NSColor, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        title = ""
        isBordered = false
        wantsLayer = true
        layer?.backgroundColor = color.cgColor
        layer?.cornerRadius = 10
        layer?.borderColor = NSColor.white.withAlphaComponent(0.65).cgColor
        layer?.borderWidth = 1
        target = self
        action = #selector(fire)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}
