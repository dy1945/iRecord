import Foundation
import AppKit
import AVFoundation
import Carbon.HIToolbox
import CoreGraphics
import ImageIO
import ScreenCaptureKit

/// A headless smoke test of the capture→encode pipeline, runnable from the
/// command line: `iRecord --selftest [seconds] [fps] [h264|hevc]`.
///
/// Records the main display for a few seconds, writes an MP4, then validates the
/// result with AVFoundation (track present, non-zero duration, plausible size).
/// Exits non-zero on any failure so it can gate CI / manual verification.
///
/// Note: ScreenCaptureKit delivers its setup/teardown callbacks on the main
/// queue, so this test must keep the main run loop spinning (never block it) and
/// call `exit()` from within a callback once finished.
enum SelfTest {
    /// Reproduces a second hotkey capture still pending when Escape closes the
    /// first overlay. No display permission or synthetic input is needed.
    @MainActor
    static func runShotEscapeLifecycle() async -> Never {
        let controller = ScreenshotController.shared
        var pending: [CheckedContinuation<[ScreenshotCapture.FrozenDisplay], Error>] = []
        var presentations = 0
        let freeze: @MainActor () async throws -> [ScreenshotCapture.FrozenDisplay] = {
            try await withCheckedThrowingContinuation { pending.append($0) }
        }
        let present: @MainActor ([ScreenshotCapture.FrozenDisplay], Bool) -> Void = { _, _ in
            presentations += 1
        }
        let first = Task { await controller.beginOverlay(scrolling: false, freeze: freeze, present: present) }
        let second = Task { await controller.beginOverlay(scrolling: false, freeze: freeze, present: present) }
        for _ in 0..<100 where pending.isEmpty { await Task.yield() }
        guard !pending.isEmpty else {
            print("[shotescapetest] FAIL: first capture request did not reach freeze")
            exit(40)
        }
        pending.removeFirst().resume(returning: [])
        await first.value
        guard presentations == 1 else {
            print("[shotescapetest] FAIL: first overlay did not open")
            exit(41)
        }
        ScreenshotOverlayController.shared.dismiss() // Escape's controller path
        for continuation in pending { continuation.resume(returning: []) }
        pending.removeAll()
        await second.value
        guard presentations == 1 else {
            print("[shotescapetest] FAIL: Escape closed the first overlay, then a pending capture reopened it")
            exit(42)
        }
        let pendingCapture = Task { await controller.beginOverlay(scrolling: false, freeze: freeze, present: present) }
        for _ in 0..<100 where pending.isEmpty { await Task.yield() }
        guard pending.count == 1 else {
            print("[shotescapetest] FAIL: new capture did not reach freeze")
            exit(43)
        }
        ScreenshotOverlayController.shared.dismiss()
        pending.removeFirst().resume(returning: [])
        await pendingCapture.value
        guard presentations == 1 else {
            print("[shotescapetest] FAIL: a capture completed after Escape reopened the overlay")
            exit(44)
        }
        print("[shotescapetest] PASS: Escape cannot reveal a queued second screenshot")
        exit(0)
    }

    /// Exercises search and the actual preview close sheet against a disposable file.
    @MainActor
    static func runWindowFlow() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let windows = [WindowInfo(id: 1, title: "Build logs", appName: "iTerm2", frame: .zero),
                       WindowInfo(id: 2, title: "产品周报", appName: "Preview", frame: .zero),
                       WindowInfo(id: 3, title: "Documentation", appName: "Chrome", frame: .zero)]
        precondition(ScreenInfo.filterWindows(windows, query: " ITERM ").map(\.id) == [1])
        precondition(ScreenInfo.filterWindows(windows, query: "LOGS").map(\.id) == [1])
        precondition(ScreenInfo.filterWindows(windows, query: "周报").map(\.id) == [2])
        precondition(ScreenInfo.filterWindows(windows, query: " ") == windows)
        precondition(ScreenInfo.filterWindows(windows, query: "absent").isEmpty)
        print("[windowflowtest] PASS: app/title search, Chinese, case, whitespace, no matches")
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("irecord-close-test-\(UUID().uuidString).mov")
        try! Data("disposable close lifecycle fixture".utf8).write(to: source)
        let controller = ExportEditorWindowController(sourceURL: source, defaultDirectory: source.deletingLastPathComponent(), captureFPS: 30, onExported: nil)
        controller.present()
        Task { @MainActor in
            defer { try? FileManager.default.removeItem(at: source) }
            guard let window = controller.window else { fatalError("No preview") }
            window.performClose(nil)
            precondition(window.isVisible && FileManager.default.fileExists(atPath: source.path))
            guard let firstSheet = window.attachedSheet else { fatalError("Missing close confirmation") }
            if let content = firstSheet.contentView {
                content.layoutSubtreeIfNeeded()
                let title = content.subviews.compactMap { $0 as? NSTextField }.first {
                    $0.stringValue == L10n.tr("Close video preview?", "关闭视频预览？")
                }
                precondition(title != nil && abs(content.bounds.maxY - title!.frame.maxY - 20) < 1,
                             "Close confirmation has excessive top whitespace")
                if let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                    content.cacheDisplay(in: content.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/irecord-close-sheet.png"))
                }
            }
            window.performClose(nil)
            precondition(window.attachedSheet === firstSheet, "Duplicate close confirmation")
            window.endSheet(firstSheet, returnCode: .alertFirstButtonReturn)
            try? await Task.sleep(nanoseconds: 350_000_000)
            precondition(window.isVisible && FileManager.default.fileExists(atPath: source.path), "Cancel discarded recording")
            print("[windowflowtest] PASS: close prompts once, Continue Editing preserves recording")
            window.performClose(nil)
            guard let secondSheet = window.attachedSheet else { fatalError("Cannot reconfirm close") }
            window.endSheet(secondSheet, returnCode: .alertSecondButtonReturn)
            try? await Task.sleep(nanoseconds: 350_000_000)
            precondition(!window.isVisible && !FileManager.default.fileExists(atPath: source.path), "Confirmed close did not clean up")
            print("[windowflowtest] PASS: confirmed close discards only the test recording")
            fflush(stdout)
            exit(0)
        }
        app.run()
        exit(1)
    }

    /// Real Vision recognition: multiline Chinese/English, crop exclusion and blank input.
    @MainActor
    static func runOCR(showWindow: Bool = false) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        func fixture(_ withText: Bool) -> CGImage {
            let image = NSImage(size: NSSize(width: 900, height: 400))
            image.lockFocus()
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: 900, height: 400).fill()
            if withText {
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 36), .foregroundColor: NSColor.black]
                ("Hello OCR 123" as NSString).draw(at: NSPoint(x: 40, y: 280), withAttributes: attrs)
                ("截图文字识别" as NSString).draw(at: NSPoint(x: 40, y: 180), withAttributes: attrs)
                ("OUTSIDE" as NSString).draw(at: NSPoint(x: 650, y: 80), withAttributes: attrs)
            }
            image.unlockFocus()
            return image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        }
        let original = fixture(true)
        let frozen = ScreenshotCapture.FrozenDisplay(displayID: CGMainDisplayID(), image: original,
                                                       frame: CGRect(x: 0, y: 0, width: 900, height: 400))
        let cropped = ScreenshotCapture.crop(globalRect: CGRect(x: 0, y: 0, width: 600, height: 400), from: [frozen])!
        let blank = fixture(false)
        let editor = AnnotationEditorView(image: NSImage(cgImage: blank, size: NSSize(width: 900, height: 400)))
        let testWindow = NSWindow(contentRect: editor.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        testWindow.contentView = editor
        editor.currentTool = .text
        func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: editor.convert(point, to: nil), modifierFlags: [],
                              timestamp: 0, windowNumber: testWindow.windowNumber, context: nil,
                              eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        editor.mouseDown(with: event(.leftMouseDown, CGPoint(x: 80, y: 80)))
        guard let field = editor.subviews.compactMap({ $0 as? NSTextField }).first,
              field.font?.pointSize == 20 else { print("[ocrtest] FAIL: small text size"); exit(1) }
        field.stringValue = "Move text"
        editor.currentTextSize = 30
        guard field.font?.pointSize == 30 else { print("[ocrtest] FAIL: active text size"); exit(1) }
        editor.mouseDown(with: event(.leftMouseDown, CGPoint(x: 84, y: 84)))
        editor.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: 124, y: 124)))
        guard NSCursor.current == NSCursor.closedHand else { print("[ocrtest] FAIL: dragging cursor"); exit(1) }
        editor.mouseUp(with: event(.leftMouseUp, CGPoint(x: 124, y: 124)))
        guard NSCursor.current == NSCursor.openHand else { print("[ocrtest] FAIL: released cursor"); exit(1) }
        guard editor.shapes.count == 1, editor.shapes[0].fontSize == 30,
              editor.shapes[0].start == CGPoint(x: 120, y: 120) else {
            print("[ocrtest] FAIL: committed text move/size"); exit(1)
        }
        print("[ocrtest] PASS: 20/30 pt text and committed text dragging")
        Task { @MainActor in
            do {
                let text = try await ScreenshotOCR.recognize(cropped)
                print("[ocrtest] result: \(text)")
                guard text.replacingOccurrences(of: " ", with: "").contains("HelloOCR123"), text.contains("截图文字识别"),
                      text.contains("\n"), !text.contains("OUTSIDE") else {
                    print("[ocrtest] FAIL: multiline/crop mismatch"); exit(1)
                }
                let empty = try await ScreenshotOCR.recognize(blank)
                guard empty.isEmpty else { print("[ocrtest] FAIL: blank input"); exit(1) }
                print("[ocrtest] PASS: Chinese, English, line breaks, selection crop, blank image")
                fflush(stdout)
                if showWindow {
                    OCRResultController.shared.showLoading { exit(0) }
                    OCRResultController.shared.showResult(CommandLine.arguments.contains("--blank") ? "" : text)
                } else {
                    verifyOCRResultWindow(text: text)
                    exit(0)
                }
            } catch { print("[ocrtest] FAIL: \(error)"); exit(1) }
        }
        if showWindow { app.run() } else { CFRunLoopRun() }
        exit(0)
    }


    @MainActor
    private static func verifyOCRResultWindow(text: String) {
        // Preserve the user's clipboard while exercising the actual Copy All button.
        let pasteboard = NSPasteboard.general
        let saved = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        defer {
            pasteboard.clearContents()
            let items = saved.map { entries -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in entries { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { pasteboard.writeObjects(items) }
        }
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        func controls() -> (NSWindow, NSTextView, NSButton, NSButton, [NSTextField]) {
            guard let window = NSApp.windows.first(where: { $0.title == L10n.tr("OCR — Extract Text", "OCR — 提取文字") && $0.isVisible }),
                  let content = window.contentView else { fatalError("Missing OCR window") }
            let views = descendants(content)
            guard let textView = views.compactMap({ $0 as? NSTextView }).first,
                  let copy = views.compactMap({ $0 as? NSButton }).first(where: { $0.title == L10n.tr("Copy All", "复制全部") }),
                  let retry = views.compactMap({ $0 as? NSButton }).first(where: { $0.title == L10n.tr("Select Again", "重新框选") }) else { fatalError("Missing OCR controls") }
            return (window, textView, copy, retry, views.compactMap { $0 as? NSTextField })
        }
        var closed = false
        OCRResultController.shared.showLoading { closed = true }
        OCRResultController.shared.showResult(text)
        let (window, editor, copy, retry, _) = controls()
        precondition(editor.isEditable && copy.isEnabled && retry.isHidden)
        let edited = text + "\nEdited text 456"
        editor.string = edited
        copy.performClick(nil)
        precondition(pasteboard.string(forType: .string) == edited, "Copy All lost edited text or line breaks")
        editor.string = ""
        let paste = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                    characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
        precondition(editor.performKeyEquivalent(with: paste) && editor.string == edited, "Paste shortcut failed")
        window.close()
        precondition(closed)
        var reselect = false
        OCRResultController.shared.showLoading { reselect = true }
        OCRResultController.shared.showResult("")
        let (_, emptyEditor, emptyCopy, again, labels) = controls()
        precondition(!emptyEditor.isEditable && !emptyCopy.isEnabled && !again.isHidden)
        precondition(labels.contains { $0.stringValue == L10n.tr("No text recognized", "未识别到文字") })
        again.performClick(nil)
        precondition(reselect, "Select Again did not return control")
        print("[ocrtest] PASS: editable result, Copy All, line breaks, Cmd+V, empty message, Select Again callback")
    }

    /// Headless verification of the scrolling-screenshot stitch engine.
    /// Builds a synthetic tall "page", simulates scroll frames (variable step
    /// sizes, including a fast jump and a no-move frame), stitches them, and
    /// verifies the result reconstructs the page pixel-accurately. A second
    /// pass overlays a sticky header and footer (like a chat input bar), which
    /// must appear exactly once in the result; one scrolls the page upwards;
    /// one draws a moving overlay-scrollbar knob that must not survive.
    /// `iRecord --stitchtest`
    static func runStitch() -> Never {
        let plain = stitchScenario(name: "plain", frameH: 480, headerH: 0, footerH: 0)
        let sticky = stitchScenario(name: "sticky header/footer", frameH: 600, headerH: 40, footerH: 70)
        let upward = stitchScenario(name: "scrolling up", frameH: 480, headerH: 0, footerH: 0, upward: true)
        let knob = stitchScenario(name: "overlay scrollbar", frameH: 480, headerH: 0, footerH: 0, knob: true)
        if plain && sticky && upward && knob {
            print("[stitchtest] PASS ✅  stitched image reconstructs the page exactly")
            exit(0)
        }
        print("[stitchtest] FAIL ❌")
        exit(6)
    }

    private static func stitchScenario(name: String, frameH: Int, headerH: Int, footerH: Int,
                                       upward: Bool = false, knob: Bool = false) -> Bool {
        let pageW = 320, pageH = 3000
        guard let page = syntheticPage(width: pageW, height: pageH) else {
            print("[stitchtest] \(name): could not build synthetic page"); return false
        }

        func frame(atTop top: Int) -> CGImage? {
            guard let crop = page.cropping(to: CGRect(x: 0, y: top, width: pageW, height: frameH)) else { return nil }
            if headerH == 0 && footerH == 0 && !knob { return crop }
            guard let ctx = CGContext(data: nil, width: pageW, height: frameH,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: pageW, height: frameH))
            // CGContext is y-up: the header is at the top, the footer at y = 0.
            ctx.setFillColor(red: 0.95, green: 0.95, blue: 0.97, alpha: 1)
            ctx.fill(CGRect(x: 0, y: frameH - headerH, width: pageW, height: headerH))
            ctx.setFillColor(red: 0.2, green: 0.25, blue: 0.3, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: pageW, height: footerH))
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 20, y: footerH / 3, width: pageW - 80, height: footerH / 3))
            if knob {
                // Knob moves down the right edge as the page scrolls.
                let k = 20 + Int(Double(top) / Double(pageH - frameH) * Double(frameH - 100))
                ctx.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
                ctx.fill(CGRect(x: pageW - 12, y: frameH - k - 60, width: 8, height: 60))
            }
            return ctx.makeImage()
        }

        // Scroll offsets (content moves up): mixed small/large steps.
        var tops = [0]
        var y = 0
        let rng: [Int] = [37, 61, 22, 90, 130, 45, 12, 200, 77, 33, 150, 28, 55, 99, 5, 250]
        var i = 0
        while y < pageH - frameH - 1 {
            y += rng[i % rng.count]; i += 1
            tops.append(min(y, pageH - frameH))
        }
        tops.append(tops.last!)    // no-movement frame at the end
        if upward { tops.reverse() }

        guard let first = frame(atTop: tops[0]),
              let stitcher = ImageStitcher(firstFrame: first, reversed: upward, scrollbarBand: knob ? 16 : 0) else {
            print("[stitchtest] \(name): init failed"); return false
        }
        var matched = 0
        var prevTop = tops.first!
        for (idx, top) in tops.dropFirst().enumerated() {
            guard let f = frame(atTop: top) else { continue }
            if let m = stitcher.append(f) {
                if m.dy > 0 {
                    matched += 1
                    if m.dy != abs(top - prevTop) {
                        print("[stitchtest] \(name) frame \(idx): dy=\(m.dy) actual=\(abs(top - prevTop))  ⚠️")
                    }
                }
                prevTop = top
            } else {
                print("[stitchtest] \(name) frame \(idx) (top=\(top)): no match (step too large)")
            }
        }

        // The bottom of the result is the frame scrolled furthest down.
        guard let result = stitcher.finalImage, let last = frame(atTop: tops.max()!) else {
            print("[stitchtest] \(name): no result"); return false
        }
        let expectedH = frameH + (tops.max()! - tops.min()!)
        print("[stitchtest] \(name): frames=\(tops.count) stitchedH=\(result.height) expectedH=\(expectedH) appended=\(matched)")

        // Verify content: rows between the sticky bands must equal the page;
        // the bottom rows must be the footer of the last frame (exactly once).
        var mismatches = 0
        if result.height == expectedH,
           let got = grayRows(result), let want = grayRows(page), let lastRows = grayRows(last) {
            for row in [headerH, expectedH / 4, expectedH / 2, expectedH * 3 / 4, expectedH - footerH - 1]
            where got[row] != want[row] {
                mismatches += 1
            }
            for k in 1...max(1, footerH) where got[expectedH - k] != lastRows[frameH - k] {
                mismatches += 1
            }
        }
        let ok = result.height == expectedH && mismatches == 0
        if !ok {
            print("[stitchtest] \(name): heightOK=\(result.height == expectedH) rowMismatches=\(mismatches)")
        }
        return ok
    }

    /// Headless verification of the still-screenshot pipeline: freeze all
    /// displays, crop the main display, save a PNG. Needs Screen Recording
    /// permission. `iRecord --shottest`
    static func runShot() -> Never {
        guard PermissionsManager.hasScreenRecordingPermission() else {
            print("[shottest] FAIL: Screen Recording permission not granted."); exit(2)
        }
        Task { @MainActor in
            do {
                let frozen = try await ScreenshotCapture.freezeDisplays()
                guard let main = frozen.first else {
                    print("[shottest] FAIL: no displays"); exit(5)
                }
                let rect = main.frame.insetBy(dx: 40, dy: 40)
                guard let img = ScreenshotCapture.crop(globalRect: rect, from: frozen) else {
                    print("[shottest] FAIL: crop returned nil"); exit(6)
                }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("irecord-shottest.png")
                let rep = NSBitmapImageRep(cgImage: img)
                guard let png = rep.representation(using: .png, properties: [:]),
                      (try? png.write(to: url)) != nil else {
                    print("[shottest] FAIL: could not write PNG"); exit(6)
                }
                let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
                print("[shottest] displays=\(frozen.count) crop=\(img.width)x\(img.height) png=\(size/1024)KB → \(url.path)")
                // Multi-format encode sanity: every configured format must encode.
                var formatReport: [String] = []
                let nsimg = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))
                for fmt in ScreenshotFormat.allCases {
                    if let data = ScreenshotFileIO.encode(image: nsimg, format: fmt) {
                        formatReport.append("\(fmt.rawValue)=\(data.count/1024)KB")
                    } else {
                        print("[shottest] FAIL: encode returned nil for \(fmt.rawValue)"); exit(7)
                    }
                }
                print("[shottest] formats: \(formatReport.joined(separator: " "))")
                if img.width > 100 && size > 10_000 {
                    print("[shottest] PASS ✅"); exit(0)
                }
                print("[shottest] FAIL ❌  (suspicious output)"); exit(6)
            } catch {
                print("[shottest] FAIL: \(error.localizedDescription)"); exit(4)
            }
        }
        CFRunLoopRun()
        exit(7)
    }

    /// Headless verification of the merged screenshot toolbar: renders the bar
    /// plus a canvas pre-populated with markers (one captioned), an arrow, a
    /// rect, a mosaic patch and a moved text — all by synthetic mouse events.
    /// `iRecord --toolbartest`, then `screencapture -l <windowNumber>`.
    static func runToolbar() -> Never {
        setvbuf(stdout, nil, _IONBF, 0)   // unbuffered: draw-time prints must survive
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        // Backdrop at 2× pixels (same scale math as the fullscreen overlay):
        // a dense block grid (mosaic always has content under it) plus one
        // black diagonal — any flip error in mosaic baking or flatten export
        // shows up immediately.
        let size = NSSize(width: 620, height: 380)
        guard let ctx = CGContext(data: nil, width: 1240, height: 760,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let cg = { () -> CGImage? in
                  ctx.setFillColor(NSColor(white: 0.93, alpha: 1).cgColor)
                  ctx.fill(CGRect(x: 0, y: 0, width: 1240, height: 760))
                  let palette = [NSColor.systemBlue, .systemOrange, .systemTeal, .systemPurple]
                  var i = 0
                  for row in 0..<6 {
                      for col in 0..<8 where (row + col) % 2 == 0 {
                          ctx.setFillColor(palette[i % palette.count].cgColor)
                          ctx.fill(CGRect(x: 30 + col * 150, y: 30 + row * 120, width: 90, height: 70))
                          i += 1
                      }
                  }
                  ctx.setStrokeColor(NSColor.black.cgColor)
                  ctx.setLineWidth(6)
                  ctx.move(to: CGPoint(x: 0, y: 0))
                  ctx.addLine(to: CGPoint(x: 1240, y: 760))
                  ctx.strokePath()
                  // Guaranteed content under the mosaic test rect (view coords
                  // 400,220–560,340 → data rows 440–680 → ctx y 80–320):
                  // red field with thin black stripes — pixelation is obvious.
                  ctx.setFillColor(NSColor.systemRed.cgColor)
                  ctx.fill(CGRect(x: 800, y: 80, width: 320, height: 240))
                  ctx.setFillColor(NSColor.black.cgColor)
                  for sx in stride(from: 812, through: 1110, by: 24) {
                      ctx.fill(CGRect(x: sx, y: 80, width: 6, height: 240))
                  }
                  return ctx.makeImage()
              }() else {
            print("[toolbartest] FAIL: could not build backdrop"); exit(5)
        }
        let img = NSImage(cgImage: cg, size: size)

        let editor = AnnotationEditorView(image: img)
        let tb = ShotToolbarView(editor: editor, scrollingMode: false) { _ in }
        let tbSize = tb.fittingSize

        let winW = max(tbSize.width + 24, size.width + 24)
        let winH = tbSize.height + 12 + size.height + 16
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: winW, height: winH),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "toolbartest"
        win.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: winW, height: winH))
        win.contentView = content
        tb.frame = NSRect(x: (winW - tbSize.width) / 2, y: winH - tbSize.height - 8,
                          width: tbSize.width, height: tbSize.height)
        content.addSubview(tb)
        editor.frame = NSRect(x: (winW - size.width) / 2, y: 8, width: size.width, height: size.height)
        content.addSubview(editor)
        win.center()
        win.makeKeyAndOrderFront(nil)
        print("[toolbartest] windowNumber=\(win.windowNumber) frame=\(win.frame)")
        fflush(stdout)

        func mouse(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: editor.convert(p, to: nil),
                               modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: win.windowNumber, context: nil,
                               eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func click(_ p: NSPoint) {
            editor.mouseDown(with: mouse(.leftMouseDown, p))
            editor.mouseUp(with: mouse(.leftMouseUp, p))
        }
        func drag(_ a: NSPoint, _ b: NSPoint) {
            editor.mouseDown(with: mouse(.leftMouseDown, a))
            editor.mouseDragged(with: mouse(.leftMouseDragged, b))
            editor.mouseUp(with: mouse(.leftMouseUp, b))
        }
        func setField(_ text: String) {
            if let tf = editor.subviews.compactMap({ $0 as? NSTextField }).last { tf.stringValue = text }
        }

        // Marker 1 with caption, marker 2 without.
        editor.currentTool = .marker
        click(NSPoint(x: 90, y: 90))
        setField("第一步")
        click(NSPoint(x: 190, y: 140))          // commits caption 1, stamps 2
        editor.commitTextField()               // commits empty caption

        editor.currentTool = .arrow
        drag(NSPoint(x: 250, y: 220), NSPoint(x: 420, y: 130))

        editor.currentTool = .rect
        drag(NSPoint(x: 60, y: 220), NSPoint(x: 200, y: 330))

        // Mosaic over the colour blocks (right side).
        editor.currentTool = .mosaic
        drag(NSPoint(x: 400, y: 220), NSPoint(x: 560, y: 340))

        // Text, committed explicitly, then dragged to a new position.
        editor.currentTool = .text
        click(NSPoint(x: 300, y: 60))
        setField("拖动我")
        editor.commitTextField()
        editor.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: 315, y: 75)))   // grabs the text
        editor.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: 370, y: 180)))
        editor.mouseUp(with: mouse(.leftMouseUp, NSPoint(x: 370, y: 180)))

        // Clamp test: with a crop set, a drag past the edge stops at the crop.
        // (Starts on empty canvas so it doesn't grab the mosaic for a move.)
        editor.cropRect = NSRect(x: 20, y: 20, width: 580, height: 340)
        editor.currentTool = .rect
        drag(NSPoint(x: 300, y: 260), NSPoint(x: 700, y: 420))

        editor.currentTool = nil

        print("[toolbartest] shapes:", editor.shapes.map { "\($0.tool.rawValue) \(Int($0.rect.minX)),\(Int($0.rect.minY)) \(Int($0.rect.width))x\(Int($0.rect.height))" }.joined(separator: " | "))

        // Export the flattened crop (what copy/save would produce) for inspection.
        let flat = editor.flattenedImage()
        if let tiff = flat.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: "/tmp/toolbar_export.png"))
            print("[toolbartest] export -> /tmp/toolbar_export.png \(png.count / 1024)KB")
        }

        app.run()
        exit(0)
    }

    static func runShotCursor() -> Never {
        do {
            for (name, cursor) in [("selection", ShotSelectionCursor.cursor),
                                   ("outside", ShotSelectionCursor.outsideCursor)] {
                let image = cursor.image
                guard image.size.width >= 30, image.size.height >= 34,
                      cursor.hotSpot == NSPoint(x: 3, y: 3),
                      let tiff = image.tiffRepresentation,
                      let bitmap = NSBitmapImageRep(data: tiff),
                      let png = bitmap.representation(using: .png, properties: [:]) else {
                    print("[cursortest] FAIL: invalid \(name) cursor image or hotspot")
                    exit(1)
                }
                let url = URL(fileURLWithPath: "/tmp/irecord-\(name)-cursor.png")
                try png.write(to: url, options: .atomic)
                print("[cursortest] PASS: \(name) cursor, hotspot=3,3, output=\(url.path)")
            }
            exit(0)
        } catch {
            print("[cursortest] FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }

    @MainActor
    static func runShotSelectionGeometry() -> Never {
        let bounds = CGRect(x: 0, y: 0, width: 500, height: 400)
        let rect = CGRect(x: 100, y: 80, width: 200, height: 160)
        guard ShotSelectionGeometry.hitTest(CGPoint(x: 200, y: 160), in: rect) == .move,
              ShotSelectionGeometry.hitTest(CGPoint(x: 100, y: 240), in: rect) == .resize(.northWest),
              ShotSelectionGeometry.hitTest(CGPoint(x: 150, y: 240), in: rect) == .resize(.north),
              ShotSelectionGeometry.hitTest(CGPoint(x: 300, y: 160), in: rect) == .resize(.east),
              ShotSelectionGeometry.hitTest(CGPoint(x: 20, y: 20), in: rect) == .none else {
            print("[selectiontest] FAIL: hit testing")
            exit(1)
        }
        let moved = ShotSelectionGeometry.moved(rect, delta: CGPoint(x: 300, y: 300), within: bounds)
        guard moved == CGRect(x: 300, y: 240, width: 200, height: 160) else {
            print("[selectiontest] FAIL: move clamp \(moved)")
            exit(2)
        }
        let resized = ShotSelectionGeometry.resized(rect, handle: .southWest,
                                                    delta: CGPoint(x: -200, y: -200), within: bounds)
        guard resized == CGRect(x: 0, y: 0, width: 300, height: 240) else {
            print("[selectiontest] FAIL: resize clamp \(resized)")
            exit(3)
        }
        let minimum = ShotSelectionGeometry.resized(rect, handle: .west,
                                                    delta: CGPoint(x: 500, y: 0), within: bounds)
        guard minimum.width == ShotSelectionGeometry.minimumSize else {
            print("[selectiontest] FAIL: minimum size \(minimum)")
            exit(4)
        }
        let editor = AnnotationEditorView(image: NSImage(size: bounds.size))
        editor.frame = bounds
        editor.cropRect = rect
        editor.currentTool = .rect
        guard editor.hitTest(CGPoint(x: 200, y: 160)) === editor,
              editor.hitTest(CGPoint(x: 100, y: 160)) == nil,
              editor.hitTest(CGPoint(x: 40, y: 40)) == nil else {
            print("[selectiontest] FAIL: annotation event routing")
            exit(5)
        }
        // hitTest receives its point in the parent (bottom-left) coordinates,
        // while the editor and cropRect use flipped (top-left) coordinates.
        let parent = NSView(frame: bounds)
        let offCenterEditor = AnnotationEditorView(image: NSImage(size: bounds.size))
        offCenterEditor.frame = bounds
        offCenterEditor.cropRect = CGRect(x: 100, y: 280, width: 200, height: 80)
        parent.addSubview(offCenterEditor)
        for tool in [ShapeTool.rect, .arrow] {
            offCenterEditor.currentTool = tool
            guard offCenterEditor.hitTest(CGPoint(x: 150, y: 80)) === offCenterEditor,
                  offCenterEditor.hitTest(CGPoint(x: 150, y: 320)) == nil else {
                print("[selectiontest] FAIL: flipped \(tool) annotation crop hit testing")
                exit(12)
            }
        }
        var recording = RecordingAreaSelection(rect: rect, hasSelection: true)
        recording.press(at: CGPoint(x: 200, y: 160))
        recording.release()
        guard recording.rect == rect else {
            print("[selectiontest] FAIL: recording click moved selection")
            exit(6)
        }
        recording.press(at: CGPoint(x: 200, y: 160))
        recording.drag(to: CGPoint(x: 240, y: 190), within: bounds)
        recording.release()
        guard recording.rect == CGRect(x: 140, y: 110, width: 200, height: 160) else {
            print("[selectiontest] FAIL: recording move \(recording.rect)")
            exit(7)
        }
        recording.press(at: CGPoint(x: 340, y: 190))
        recording.drag(to: CGPoint(x: 370, y: 190), within: bounds)
        recording.release()
        guard recording.rect == CGRect(x: 140, y: 110, width: 230, height: 160) else {
            print("[selectiontest] FAIL: recording edge resize \(recording.rect)")
            exit(8)
        }
        recording.press(at: CGPoint(x: 20, y: 20))
        recording.drag(to: CGPoint(x: 80, y: 70), within: bounds)
        recording.release()
        guard recording.rect == CGRect(x: 20, y: 20, width: 60, height: 50) else {
            print("[selectiontest] FAIL: recording redraw \(recording.rect)")
            exit(9)
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("irecord-export-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let source = tempDir.appendingPathComponent("source.mp4")
            try Data("new".utf8).write(to: source)
            let existing = tempDir.appendingPathComponent("clip.mp4")
            try Data("old".utf8).write(to: existing)
            let saved = try RecordingExportDestination.save(source, in: tempDir,
                                                            baseName: "clip", extension: "mp4")
            guard saved.lastPathComponent == "clip-1.mp4",
                  try Data(contentsOf: saved) == Data("new".utf8),
                  try Data(contentsOf: existing) == Data("old".utf8) else {
                print("[selectiontest] FAIL: configured directory export")
                exit(10)
            }
        } catch {
            print("[selectiontest] FAIL: configured directory export: \(error)")
            exit(11)
        }
        verifyPersistentShotSelection()
        print("[selectiontest] PASS: screenshot geometry, inside/outside double-click copies annotations/text, Escape preserves clipboard, cross-display copy, cursors and persistent editing, recording move/resize/redraw, configured directory export")
        exit(0)
    }

    /// Exercise the overlay's real mouse handlers without showing a window or
    /// capturing the user's screen. Accidental clicks must preserve editing.
    @MainActor
    private static func verifyPersistentShotSelection() {
        _ = NSApplication.shared
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        guard let image = syntheticPage(width: 1000, height: 800) else {
            print("[selectiontest] FAIL: screenshot interaction fixture")
            exit(13)
        }
        let frozen = ScreenshotCapture.FrozenDisplay(displayID: 0, image: image, frame: bounds)
        // Use the production image writer with an isolated board; regression
        // checks must never replace the user's real clipboard.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        func pixels(_ image: NSImage) -> Data {
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let context = CGContext(data: nil, width: cg.width, height: cg.height,
                                          bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let data = context.data else {
                print("[selectiontest] FAIL: cannot read exported pixels")
                exit(33)
            }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return Data(bytes: data, count: cg.width * cg.height * 4)
        }
        func clipboardMatches(_ expected: NSImage) -> Bool {
            guard let copied = NSImage(pasteboard: pasteboard) else { return false }
            return pixels(copied) == pixels(expected)
        }
        // Mirror ShotOverlayWindow.sendEvent: intercept before AppKit chooses
        // the current hit view, then keep the original press target for drags.
        // Replayed presses use the same dispatch path as the original event.
        func eventRouter(for view: ShotOverlayView) -> (NSEvent) -> Void {
            var pressedTarget: NSView?
            func forward(_ event: NSEvent) {
                switch event.type {
                case .leftMouseDown:
                    let point = view.convert(event.locationInWindow, from: nil)
                    let target = view.hitTest(point) ?? view
                    pressedTarget = target
                    target.mouseDown(with: event)
                case .leftMouseDragged:
                    (pressedTarget ?? view).mouseDragged(with: event)
                case .leftMouseUp:
                    (pressedTarget ?? view).mouseUp(with: event)
                    pressedTarget = nil
                default: break
                }
            }
            return { event in
                if !view.handleDoubleClick(event, forward: forward) { forward(event) }
            }
        }
        for (scrolling, autoSelection) in [(false, false), (true, false), (false, true), (true, true)] {
            let view = ShotOverlayView(frozen: frozen, scrolling: scrolling)
            let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            view.frame = bounds
            window.contentView = view
            var actions: [ShotAction] = []
            var exportedImage: NSImage?
            view.onAction = { rect, action in
                actions.append(action)
                if action == .copy {
                    guard let crop = ScreenshotCapture.crop(globalRect: rect, from: [frozen]) else {
                        print("[selectiontest] FAIL: copy did not receive the selected crop")
                        exit(34)
                    }
                    let result = NSImage(cgImage: crop, size: rect.size)
                    exportedImage = result
                    ScreenshotFileIO.copyToClipboard(image: result, pasteboard: pasteboard)
                }
            }
            view.onEditedAction = { image, action in
                actions.append(action)
                if action == .copy {
                    exportedImage = image
                    ScreenshotFileIO.copyToClipboard(image: image, pasteboard: pasteboard)
                }
            }

            func event(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                   clickCount: clicks, pressure: 1)!
            }
            let dispatch = eventRouter(for: view)
            func click(_ point: CGPoint, clicks: Int = 1) {
                if clicks >= 2 { click(point, clicks: 1) }
                dispatch(event(.leftMouseDown, point, clicks: clicks))
                dispatch(event(.leftMouseUp, point, clicks: clicks))
            }
            func drag(_ start: CGPoint, to end: CGPoint, clicks: Int = 1) {
                if clicks >= 2 { click(start, clicks: 1) }
                dispatch(event(.leftMouseDown, start, clicks: clicks))
                dispatch(event(.leftMouseDragged, end, clicks: clicks))
                dispatch(event(.leftMouseUp, end, clicks: clicks))
            }
            // A global shortcut opens this overlay while another app is key.
            // AppKit must deliver the first press, or the first drag is lost.
            guard view.acceptsFirstMouse(for: event(.leftMouseDown, CGPoint(x: 200, y: 200))) else {
                print("[selectiontest] FAIL: first drag is swallowed while the overlay activates")
                exit(38)
            }
            guard view.cursor(at: CGPoint(x: 50, y: 700)) === ShotSelectionCursor.cursor else {
                print("[selectiontest] FAIL: initial selection must retain the selection cursor")
                exit(21)
            }
            if autoSelection {
                view.adoptAutoSelection(globalRect: CGRect(x: 200, y: 200, width: 400, height: 300), lock: true)
            } else {
                drag(CGPoint(x: 200, y: 200), to: CGPoint(x: 600, y: 500))
            }
            guard let toolbar = view.subviews.compactMap({ $0 as? ShotToolbarView }).first else {
                print("[selectiontest] FAIL: selection did not enter editing")
                exit(14)
            }
            let outsidePoint = CGPoint(x: 50, y: 700)
            let insidePoint = CGPoint(x: 400, y: 350)
            // This point is geometrically outside the crop, but remains an
            // interactive resize edge rather than an outside cancel target.
            let edgePoint = CGPoint(x: 200 - ShotSelectionGeometry.hitSlop + 1, y: 350)
            let toolbarPoint = CGPoint(x: toolbar.frame.midX, y: toolbar.frame.midY)
            let initialEdgeCursor = autoSelection ? ShotSelectionCursor.cursor : NSCursor.resizeLeftRight
            // A dragged region is committed on release (plain pointer inside);
            // an auto-selection keeps the selection cursor until confirmed.
            let initialInsideCursor = autoSelection ? ShotSelectionCursor.cursor : NSCursor.arrow
            guard view.cursor(at: outsidePoint) === ShotSelectionCursor.outsideCursor,
                  view.cursor(at: insidePoint) == initialInsideCursor,
                  view.cursor(at: edgePoint) == initialEdgeCursor,
                  view.cursor(at: toolbarPoint) == NSCursor.arrow else {
                print("[selectiontest] FAIL: selected region cursor routing (scrolling=\(scrolling), autoSelection=\(autoSelection))")
                exit(22)
            }
            if autoSelection {
                // Auto-selection already displays the editing toolbar; users
                // must be able to leave before their first confirmation click.
                click(outsidePoint, clicks: 2)
                guard actions == [.copy], let copied = exportedImage,
                      copied.size == NSSize(width: 400, height: 300), clipboardMatches(copied) else {
                    print("[selectiontest] FAIL: outside double-click must copy an uncommitted auto-selection")
                    exit(26)
                }
                actions.removeAll()
            }
            let editor = view.subviews.compactMap { $0 as? AnnotationEditorView }.first
            let originalCrop = editor?.cropRect
            if let editor {
                let plainPixels = pixels(editor.flattenedImage())
                editor.currentTool = .rect
                guard view.cursor(at: insidePoint) == NSCursor.crosshair,
                      view.cursor(at: outsidePoint) === ShotSelectionCursor.outsideCursor else {
                    print("[selectiontest] FAIL: annotation tool must preserve outside cursor and interior drawing cursor")
                    exit(24)
                }
                drag(CGPoint(x: 250, y: 300), to: CGPoint(x: 330, y: 340))
                let rectanglePixels = pixels(editor.flattenedImage())
                editor.currentTool = .arrow
                drag(CGPoint(x: 400, y: 420), to: CGPoint(x: 500, y: 460))
                guard editor.shapes.count == 2 else {
                    print("[selectiontest] FAIL: rectangle and arrow gestures must create annotations")
                    exit(18)
                }
                click(outsidePoint, clicks: 2)
                guard actions == [.copy], let copied = exportedImage,
                      copied.size == NSSize(width: 400, height: 300), clipboardMatches(copied),
                      pixels(copied) == pixels(editor.flattenedImage()),
                      rectanglePixels != plainPixels, pixels(copied) != rectanglePixels else {
                    print("[selectiontest] FAIL: outside copy must preserve rectangle and arrow pixels")
                    exit(35)
                }
                actions.removeAll()
                exportedImage = nil
            }
            click(outsidePoint)
            drag(outsidePoint, to: CGPoint(x: 55, y: 705))
            guard toolbar.superview === view, !toolbar.isHidden,
                  scrolling || (editor?.superview === view && editor?.cropRect == originalCrop),
                  scrolling || editor?.shapes.count == 2,
                  actions.isEmpty else {
                print("[selectiontest] FAIL: blank click discarded screenshot editing (scrolling=\(scrolling), autoSelection=\(autoSelection))")
                exit(15)
            }
            for end in [CGPoint(x: 150, y: 700), CGPoint(x: 50, y: 600)] {
                drag(outsidePoint, to: end, clicks: 2)
                guard actions.isEmpty, toolbar.superview === view, !toolbar.isHidden,
                      scrolling || editor?.cropRect == originalCrop else {
                    print("[selectiontest] FAIL: horizontal/vertical double-click-count drag must not copy or discard selection")
                    exit(45)
                }
            }
            guard view.cursor(at: edgePoint) == NSCursor.resizeLeftRight else {
                print("[selectiontest] FAIL: committed selection must expose resize cursor")
                exit(25)
            }
            if let editor {
                for tool in [ShapeTool.rect, .arrow] {
                    editor.currentTool = tool
                    let originalShapeCount = editor.shapes.count
                    let start = tool == .rect ? CGPoint(x: 520, y: 280) : CGPoint(x: 360, y: 260)
                    let end = tool == .rect ? CGPoint(x: 560, y: 320) : CGPoint(x: 430, y: 300)
                    drag(start, to: end, clicks: 2)
                    guard actions.isEmpty, editor.shapes.count == originalShapeCount + 1 else {
                        print("[selectiontest] FAIL: double-click-count \(tool) drag must draw without copying")
                        exit(42)
                    }
                    click(insidePoint, clicks: 2)
                    guard actions == [.copy], let copied = exportedImage, clipboardMatches(copied),
                          editor.shapes.count == originalShapeCount + 1,
                          pixels(copied) == pixels(editor.flattenedImage()) else {
                        print("[selectiontest] FAIL: interior double-click with \(tool) active must copy once")
                        exit(43)
                    }
                    actions.removeAll()
                }
            }
            editor?.currentTool = nil
            click(insidePoint, clicks: 2)
            guard actions == [.copy], let copiedInside = exportedImage, clipboardMatches(copiedInside) else {
                print("[selectiontest] FAIL: interior double-click with no active tool must copy once")
                exit(44)
            }
            actions.removeAll()
            click(edgePoint, clicks: 2)
            dispatch(event(.leftMouseDown, insidePoint, clicks: 2))
            dispatch(event(.leftMouseUp, outsidePoint, clicks: 2))
            view.rightMouseDown(with: event(.rightMouseDown, outsidePoint))
            guard actions.isEmpty, toolbar.superview === view, !toolbar.isHidden else {
                print("[selectiontest] FAIL: resize-edge double-click, outside mouse release or right-click finished or cancelled screenshot (scrolling=\(scrolling))")
                exit(16)
            }
            // A deliberate new selection still works after the ignored clicks.
            drag(CGPoint(x: 650, y: 550), to: CGPoint(x: 900, y: 720), clicks: 2)
            let newEditor = view.subviews.compactMap { $0 as? AnnotationEditorView }.first
            guard scrolling || (newEditor !== editor && newEditor?.cropRect == CGRect(x: 650, y: 80, width: 250, height: 170)),
                  actions.isEmpty else {
                print("[selectiontest] FAIL: deliberate reselection must remain available")
                exit(19)
            }
            if let newEditor {
                for (label, textPoint, finishPoint) in [
                    ("outside", CGPoint(x: 700, y: 640), outsidePoint),
                    ("inside", CGPoint(x: 700, y: 600), CGPoint(x: 680, y: 690))
                ] {
                    let withoutText = pixels(newEditor.flattenedImage())
                    newEditor.currentTool = .text
                    click(textPoint)
                    guard let textField = newEditor.subviews.compactMap({ $0 as? NSTextField }).first else {
                        print("[selectiontest] FAIL: text gesture must begin an inline input field")
                        exit(29)
                    }
                    let pendingText = "文字输入回归-" + label
                    textField.stringValue = pendingText
                    let fieldPoint = textField.convert(CGPoint(x: textField.bounds.midX,
                                                                y: textField.bounds.midY), to: view)
                    let fieldTarget = view.hitTest(fieldPoint)
                    guard fieldTarget === textField || fieldTarget?.isDescendant(of: textField) == true else {
                        print("[selectiontest] FAIL: inline text field must remain clickable")
                        exit(30)
                    }
                    guard newEditor.hitTest(outsidePoint) == nil, view.hitTest(outsidePoint) === view else {
                        print("[selectiontest] FAIL: active inline text field swallowed an outside click")
                        exit(31)
                    }
                    click(finishPoint, clicks: 2)
                    guard actions == [.copy], let copied = exportedImage,
                          copied.size == NSSize(width: 250, height: 170), clipboardMatches(copied),
                          newEditor.shapes.contains(where: { $0.tool == .text && $0.text == pendingText }),
                          pixels(copied) != withoutText else {
                        print("[selectiontest] FAIL: \(label) double-click must copy pending inline text pixels")
                        exit(32)
                    }
                    actions.removeAll()
                }
            }
            let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: "\r",
                                         charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            view.keyDown(with: enter)
            guard actions.count == 1, actions.first == (scrolling ? .scrolling : .copy) else {
                print("[selectiontest] FAIL: explicit completion must remain available")
                exit(20)
            }
            actions.removeAll()
            click(outsidePoint, clicks: 2)
            guard actions.count == 1, actions.first == .copy else {
                print("[selectiontest] FAIL: outside double-click must copy exactly once (scrolling=\(scrolling), autoSelection=\(autoSelection))")
                exit(23)
            }
            actions.removeAll()
            let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                          charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
            let clipboardVersion = pasteboard.changeCount
            view.keyDown(with: escape)
            guard actions == [.cancel], pasteboard.changeCount == clipboardVersion else {
                print("[selectiontest] FAIL: explicit Escape must still cancel")
                exit(17)
            }
            window.close()
        }

        // Real double-clicks arrive as a complete first click followed by the
        // second press/release. Text creates a child field on the first click;
        // the window-level route must still see the second click in that field.
        for (tool, pendingText, textBeforeMarker) in [(ShapeTool.text, "", ""), (.marker, "", ""),
                                                       (.text, "文字双击回归", ""), (.marker, "标号双击回归", ""),
                                                       (.marker, "", "切换工具前的文字")] {
            let view = ShotOverlayView(frozen: frozen, scrolling: false)
            let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            view.frame = bounds
            window.contentView = view
            let selectedRect = CGRect(x: 200, y: 200, width: 400, height: 300)
            view.adoptAutoSelection(globalRect: selectedRect, lock: true)
            guard let editor = view.subviews.compactMap({ $0 as? AnnotationEditorView }).first else {
                print("[selectiontest] FAIL: missing editor for real double-click sequence")
                exit(46)
            }
            var actions: [ShotAction] = []
            var exportedImage: NSImage?
            view.onAction = { rect, action in
                actions.append(action)
                if action == .copy, let crop = ScreenshotCapture.crop(globalRect: rect, from: [frozen]) {
                    let result = NSImage(cgImage: crop, size: rect.size)
                    exportedImage = result
                    ScreenshotFileIO.copyToClipboard(image: result, pasteboard: pasteboard)
                }
            }
            view.onEditedAction = { image, action in
                actions.append(action)
                if action == .copy {
                    exportedImage = image
                    ScreenshotFileIO.copyToClipboard(image: image, pasteboard: pasteboard)
                }
            }
            let dispatch = eventRouter(for: view)
            func click(_ point: CGPoint, clicks: Int) {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    dispatch(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                               timestamp: 0, windowNumber: window.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!)
                }
            }
            // A newly opened overlay can inherit clickCount=2 from the
            // menu click that launched it. Without a first click in this
            // overlay, those events must not complete the screenshot.
            for point in [CGPoint(x: 80, y: 700), CGPoint(x: 400, y: 350)] {
                click(point, clicks: 2)
                guard actions.isEmpty, editor.shapes.isEmpty, view.hasLockedSelection else {
                    print("[selectiontest] FAIL: inherited initial clickCount=2 must not copy or exit")
                    exit(51)
                }
            }
            editor.currentTool = tool
            if tool == .marker {
                click(CGPoint(x: 500, y: 300), clicks: 1)
                guard let existingCaption = editor.subviews.compactMap({ $0 as? NSTextField }).first else {
                    print("[selectiontest] FAIL: missing existing marker caption")
                    exit(47)
                }
                existingCaption.stringValue = "已有标号"
                editor.commitTextField()
            }
            let initialShapeCount = editor.shapes.count
            let initialPixels = pixels(editor.flattenedImage())
            if !textBeforeMarker.isEmpty {
                editor.currentTool = .text
                click(CGPoint(x: 280, y: 470), clicks: 1)
                guard let pendingField = editor.subviews.compactMap({ $0 as? NSTextField }).first else {
                    print("[selectiontest] FAIL: missing pending text before switching to marker")
                    exit(52)
                }
                pendingField.stringValue = textBeforeMarker
                editor.currentTool = .marker
            }
            let firstPoint = CGPoint(x: 320, y: 380)
            let secondPoint = CGPoint(x: 323, y: 377)
            click(firstPoint, clicks: 1)
            guard let field = editor.subviews.compactMap({ $0 as? NSTextField }).first else {
                print("[selectiontest] FAIL: first \(tool) click must begin inline editing")
                exit(48)
            }
            field.stringValue = pendingText
            if tool == .text {
                let target = view.hitTest(secondPoint)
                guard target === field || target?.isDescendant(of: field) == true else {
                    print("[selectiontest] FAIL: real second click must target the newly created text field")
                    exit(49)
                }
            }
            click(secondPoint, clicks: 2)
            let expectedShapeCount = initialShapeCount + (pendingText.isEmpty ? 0 : 1)
                + (textBeforeMarker.isEmpty ? 0 : 1)
            guard actions == [.copy], let copied = exportedImage, clipboardMatches(copied),
                  copied.size == selectedRect.size, editor.shapes.count == expectedShapeCount,
                  pendingText.isEmpty || (editor.shapes.contains(where: { $0.text == pendingText }) &&
                                          pixels(copied) != initialPixels),
                  textBeforeMarker.isEmpty || (editor.shapes.contains(where: { $0.tool == .text && $0.text == textBeforeMarker }) &&
                                               pixels(copied) != initialPixels),
                  tool != .marker || editor.shapes.contains(where: { $0.tool == .marker && $0.text == "已有标号" }) else {
                print("[selectiontest] FAIL: real \(tool) double-click must copy once, preserve pending text/existing markers, and add no empty annotation")
                exit(50)
            }
            window.close()
        }

        // ESC must cancel immediately even when an annotation tool or AppKit's
        // inline text field owns first responder, without changing clipboard.
        let escapeCases: [(String, ShapeTool?, Bool)] = [
            ("idle", nil, false), ("rectangle", .rect, false), ("arrow", .arrow, false),
            ("text canvas", .text, false), ("text field", .text, true),
            ("marker caption", .marker, true)
        ]
        for (label, tool, useFieldDelegate) in escapeCases {
            let view = ShotOverlayView(frozen: frozen, scrolling: false)
            let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            view.frame = bounds
            window.contentView = view
            view.adoptAutoSelection(globalRect: CGRect(x: 200, y: 200, width: 400, height: 300), lock: true)
            guard let editor = view.subviews.compactMap({ $0 as? AnnotationEditorView }).first else {
                print("[selectiontest] FAIL: missing editor for Escape case \(label)")
                exit(36)
            }
            var actions: [ShotAction] = []
            view.onAction = { _, action in actions.append(action) }
            view.onEditedAction = { image, action in
                actions.append(action)
                if action == .copy { ScreenshotFileIO.copyToClipboard(image: image, pasteboard: pasteboard) }
            }
            editor.currentTool = tool
            if tool == .text || tool == .marker {
                let point = editor.convert(CGPoint(x: 300, y: 350), to: nil)
                let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                               timestamp: 0, windowNumber: window.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                editor.mouseDown(with: event)
                guard let field = editor.subviews.compactMap({ $0 as? NSTextField }).first else {
                    print("[selectiontest] FAIL: missing pending text for Escape case \(label)")
                    exit(37)
                }
                field.stringValue = "应放弃的未提交文字"
            }
            pasteboard.clearContents()
            pasteboard.setString("preserve existing clipboard", forType: .string)
            let clipboardVersion = pasteboard.changeCount
            if useFieldDelegate {
                guard let field = editor.subviews.compactMap({ $0 as? NSTextField }).first,
                      field.delegate === editor,
                      let fieldEditor = window.fieldEditor(true, for: field) as? NSTextView,
                      field.delegate?.control?(field, textView: fieldEditor,
                                               doCommandBy: #selector(NSResponder.cancelOperation(_:))) == true else {
                    print("[selectiontest] FAIL: inline field did not handle Escape for \(label)")
                    exit(38)
                }
            } else {
                let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                              windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                              charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
                editor.keyDown(with: escape)
            }
            guard actions == [.cancel], pasteboard.changeCount == clipboardVersion,
                  pasteboard.string(forType: .string) == "preserve existing clipboard" else {
                print("[selectiontest] FAIL: Escape must cancel once and preserve clipboard for \(label)")
                exit(39)
            }
            window.close()
        }

        // A double-click on the other display must export the actual selected
        // display's crop. Merely emitting `.copy` from the blank display could
        // accidentally capture the entire wrong monitor.
        let selectedDisplay = ShotOverlayView(frozen: frozen, scrolling: false)
        let selectedWindow = NSWindow(contentRect: bounds, styleMask: .borderless,
                                      backing: .buffered, defer: false)
        selectedWindow.isReleasedWhenClosed = false
        selectedDisplay.frame = bounds
        selectedWindow.contentView = selectedDisplay
        let selectedRect = CGRect(x: 200, y: 200, width: 400, height: 300)
        selectedDisplay.adoptAutoSelection(globalRect: selectedRect, lock: true)
        var selectedActions: [ShotAction] = []
        var copiedRect: CGRect?
        selectedDisplay.onAction = { rect, action in
            selectedActions.append(action)
            if action == .copy {
                copiedRect = rect
                guard let crop = ScreenshotCapture.crop(globalRect: rect, from: [frozen]) else {
                    print("[selectiontest] FAIL: cross-display copy lost selected crop")
                    exit(40)
                }
                ScreenshotFileIO.copyToClipboard(image: NSImage(cgImage: crop, size: rect.size),
                                                 pasteboard: pasteboard)
            }
        }
        let otherDisplay = ShotOverlayView(frozen: frozen, scrolling: false)
        let otherWindow = NSWindow(contentRect: bounds, styleMask: .borderless,
                                   backing: .buffered, defer: false)
        otherWindow.isReleasedWhenClosed = false
        otherDisplay.frame = bounds
        otherWindow.contentView = otherDisplay
        otherDisplay.hasSelectionInSession = { selectedDisplay.hasLockedSelection }
        otherDisplay.onCopySelectionInSession = { selectedDisplay.copySelectionAndExit() }
        var otherActions: [ShotAction] = []
        otherDisplay.onAction = { _, action in otherActions.append(action) }
        let blank = CGPoint(x: 50, y: 700)
        guard !otherDisplay.hasLockedSelection,
              otherDisplay.cursor(at: blank) === ShotSelectionCursor.outsideCursor else {
            print("[selectiontest] FAIL: other display must show outside cursor for the session selection")
            exit(27)
        }
        let dispatchOther = eventRouter(for: otherDisplay)
        for clicks in [1, 2] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: blank, modifierFlags: [],
                                               timestamp: 0, windowNumber: otherWindow.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: clicks,
                                               pressure: 1)!
                dispatchOther(event)
            }
            guard otherActions.isEmpty, selectedActions == (clicks == 1 ? [] : [.copy]),
                  otherDisplay.cursor(at: blank) === ShotSelectionCursor.outsideCursor else {
                print("[selectiontest] FAIL: other display blank click must preserve, double-click must copy selected display")
                exit(28)
            }
        }
        guard copiedRect == selectedRect, let copied = NSImage(pasteboard: pasteboard),
              let expected = ScreenshotCapture.crop(globalRect: selectedRect, from: [frozen]),
              copied.size == selectedRect.size,
              pixels(copied) == pixels(NSImage(cgImage: expected, size: selectedRect.size)) else {
            print("[selectiontest] FAIL: cross-display clipboard contains the wrong crop")
            exit(41)
        }
        otherWindow.close()
        selectedWindow.close()
    }

    /// Deterministic synthetic page: horizontal bands filled with
    /// pseudo-random blocks — plenty of high-frequency detail for matching.
    private static func syntheticPage(width: Int, height: Int) -> CGImage? {        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        var seed: UInt64 = 12345
        func rand() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) & 0xFF) / 255.0
        }
        for y in stride(from: 0, to: height, by: 24) {
            for x in stride(from: 0, to: width, by: 24) {
                ctx.setFillColor(red: rand(), green: rand(), blue: rand(), alpha: 1)
                ctx.fill(CGRect(x: x, y: y, width: 24, height: 24))
            }
        }
        return ctx.makeImage()
    }

    /// Per-row average luminance of an image, for fast row comparison.
    private static func grayRows(_ image: CGImage) -> [Int]? {
        guard let data = image.dataProvider?.data, let base = CFDataGetBytePtr(data) else { return nil }
        let bpl = image.bytesPerRow
        let bpp = max(1, image.bitsPerPixel / 8)
        var rows = [Int]()
        rows.reserveCapacity(image.height)
        for y in 0..<image.height {
            var sum = 0
            let row = base + y * bpl
            for x in stride(from: 0, to: image.width, by: 8) {
                let off = x * bpp
                sum += Int(row[off]) + Int(row[off + 1]) + Int(row[off + 2])
            }
            rows.append(sum)
        }
        return rows
    }

    final class Runner: NSObject, ScreenRecorderDelegate, @unchecked Sendable {
        let recorder = ScreenRecorder()
        var onFinish: ((URL) -> Void)?

        func recorder(_ recorder: ScreenRecorder, didChangeState state: RecorderState) {
            if case .failed(let m) = state {
                print("[selftest] FAIL (state): \(m)")
                exit(4)
            }
        }
        func recorder(_ recorder: ScreenRecorder, didFinishRecordingTo url: URL, interruption: Error?) {
            if let onFinish { onFinish(url) } else { SelfTest.validate(url) }
        }
        func recorder(_ recorder: ScreenRecorder, didFailWith error: Error) {
            print("[selftest] FAIL: \(error.localizedDescription)")
            exit(4)
        }
    }

    // Kept alive for the duration of the run loop.
    private static let runner = Runner()

    /// Presses Return while it's taken for a session and checks that it arrives.
    /// Pressing a key needs Accessibility permission; without it only taking
    /// the keys and giving them back is checked.
    @MainActor
    static func runSessionKeys() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let manager = ShortcutManager.shared
        func fail(_ reason: String) -> Never { print("[hotkeytest] FAIL: \(reason)"); exit(6) }
        let keys: [(keyCode: Int, action: () -> Void)] = [
            (kVK_Return, { print("[hotkeytest] PASS: Return arrived"); exit(0) }),
            (kVK_Escape, { fail("Escape arrived instead") })
        ]
        guard manager.beginSessionKeys(keys) else { fail("keys not available") }
        manager.endSessionKeys()
        guard manager.beginSessionKeys(keys) else { fail("keys were not given back") }
        guard CGPreflightPostEventAccess() else {
            print("[hotkeytest] PASS: keys taken and given back (key press not tested: no permission)"); exit(0)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            for down in [true, false] {
                CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: down)?.post(tap: .cghidEventTap)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { fail("Return did not arrive") }
        app.run()
        exit(7)
    }

    /// Records with system audio, then either pauses for 3 s in the middle or
    /// fakes a capture interruption, and checks the resulting movie.
    static func runReliability(interrupting: Bool) -> Never {
        let tag = interrupting ? "[interrupttest]" : "[pausetest]"
        guard PermissionsManager.hasScreenRecordingPermission() else {
            print("\(tag) FAIL: Screen Recording permission not granted."); exit(2)
        }
        var config = RecordingConfiguration(target: .display(displayID: CGMainDisplayID()))
        config.fps = 30
        config.outputFormat = .mov
        config.captureSystemAudio = true
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("irecord-reliability.mov")
        runner.recorder.delegate = runner
        runner.onFinish = { url in
            Task {
                do {
                    let asset = AVURLAsset(url: url)
                    var ends: [Double] = []
                    for type in [AVMediaType.video, .audio] {
                        guard let track = try await asset.loadTracks(withMediaType: type).first else { continue }
                        ends.append(try await track.load(.timeRange).end.seconds)
                    }
                    print("\(tag) video/audio end at \(ends) s, first frame took \(runner.recorder.firstFrameLatency) s")
                    // About 4 s recorded; a pause that leaked in would make it 7.
                    let ok = ends.count == 2 && ends.allSatisfy { $0 > 2 && $0 < 5.5 } && abs(ends[0] - ends[1]) < 0.2
                    print("\(tag) \(ok ? "PASS" : "FAIL")"); exit(ok ? 0 : 6)
                } catch { print("\(tag) FAIL: \(error.localizedDescription)"); exit(6) }
            }
        }
        runner.recorder.start(configuration: config, outputURL: url)
        func at(_ seconds: Double, _ body: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: body)
        }
        if interrupting {
            at(5) { runner.recorder.interrupt(RecorderError.targetNotFound) }
        } else {
            at(3) { runner.recorder.pause() }
            at(6) { runner.recorder.resume() }
            at(8) { runner.recorder.stop() }
        }
        at(30) { print("\(tag) FAIL: timed out"); exit(3) }
        CFRunLoopRun()
        exit(7)
    }

    static func run(arguments: [String]) -> Never {
        let seconds = arguments.count > 0 ? (Double(arguments[0]) ?? 3.0) : 3.0
        let fps = arguments.count > 1 ? (Int(arguments[1]) ?? 60) : 60
        let mode = arguments.count > 2 ? arguments[2].lowercased() : "h264"
        let codec: VideoCodec = (mode == "hevc") ? .hevc : .h264
        let format: OutputFormat = (mode == "gif") ? .gif : .mp4

        print("[selftest] screen permission preflight: \(PermissionsManager.hasScreenRecordingPermission())")
        guard PermissionsManager.hasScreenRecordingPermission() else {
            print("[selftest] FAIL: Screen Recording permission not granted for this binary's bundle.")
            print("[selftest] Grant it in System Settings ▸ Privacy & Security ▸ Screen Recording, then re-run.")
            exit(2)
        }

        runner.recorder.delegate = runner

        var config = RecordingConfiguration(target: .display(displayID: CGMainDisplayID()))
        config.fps = fps
        config.codec = codec
        config.outputFormat = format

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("irecord-selftest.mp4")

        print("[selftest] recording main display for \(seconds)s @ \(fps)fps (\(codec.displayName))…")
        runner.recorder.start(configuration: config, outputURL: url)

        // Stop after N seconds (on main, where the run loop is live).
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            runner.recorder.stop()
        }
        // Hard timeout safety net.
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 25) {
            print("[selftest] FAIL: timed out waiting for recording to finish.")
            exit(3)
        }

        // Keep the main run loop alive; exit() is called from a callback.
        CFRunLoopRun()
        exit(7) // unreachable
    }

    /// Records ~2s, then exercises the editor's export pipeline (trim + resize +
    /// fps + format) via `ExportEngine`, and validates the converted output.
    /// `iRecord --exporttest [mp4|hevc|mov|gif]`
    static func runExport(arguments: [String]) -> Never {
        let modeArg = arguments.first?.lowercased() ?? "mp4"
        let (format, codec): (OutputFormat, VideoCodec) = {
            switch modeArg {
            case "hevc": return (.mp4, .hevc)
            case "mov": return (.mov, .hevc)
            case "gif": return (.gif, .h264)
            default: return (.mp4, .h264)
            }
        }()

        guard PermissionsManager.hasScreenRecordingPermission() else {
            print("[exporttest] FAIL: Screen Recording permission not granted.")
            exit(2)
        }

        runner.recorder.delegate = runner
        var config = RecordingConfiguration(target: .display(displayID: CGMainDisplayID()))
        config.fps = 60
        config.codec = .h264
        config.outputFormat = .mov
        config.captureSystemAudio = true
        let muted = arguments.contains("mute")

        let src = FileManager.default.temporaryDirectory.appendingPathComponent("irecord-exporttest-src.mov")
        print("[exporttest] recording 2s intermediate…")
        runner.recorder.start(configuration: config, outputURL: src)

        runner.onFinish = { url in
            print("[exporttest] recorded intermediate; running export (\(modeArg))…")
            Task {
                do {
                    // Trim to 0.5–1.5s and downscale to half size at 30fps.
                    let asset = AVURLAsset(url: url)
                    let track = try await asset.loadTracks(withMediaType: .video).first!
                    let natural = try await track.load(.naturalSize)
                    let half = CGSize(width: natural.width/2, height: natural.height/2)
                    let range = CMTimeRange(start: CMTime(seconds: 0.5, preferredTimescale: 600),
                                            duration: CMTime(seconds: 1.0, preferredTimescale: 600))
                    let opts = ExportOptions(timeRange: range, renderSize: half, fps: 30, format: format, codec: codec,
                                             includesAudio: !muted)
                    let out = try await ExportEngine.export(source: url, options: opts)
                    SelfTest.validateExport(out, expectedSize: half, expectedDuration: 1.0, expectsAudio: !muted)
                } catch {
                    print("[exporttest] FAIL: \(error.localizedDescription)")
                    exit(5)
                }
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { runner.recorder.stop() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 40) {
            print("[exporttest] FAIL: timed out.")
            exit(3)
        }
        CFRunLoopRun()
        exit(7)
    }

    static func validateExport(_ url: URL, expectedSize: CGSize, expectedDuration: Double, expectsAudio: Bool) {
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
        if url.pathExtension == "gif" {
            if let s = CGImageSourceCreateWithURL(url as CFURL, nil) {
                let frames = CGImageSourceGetCount(s)
                print("[exporttest] gif frames=\(frames) size=\(size/1024)KB")
                if frames >= 2 && size > 1024 { print("[exporttest] PASS ✅ \(url.path)"); exit(0) }
            }
            print("[exporttest] FAIL ❌ invalid gif"); exit(6)
        }
        let asset = AVURLAsset(url: url)
        Task {
            do {
                let dur = try await asset.load(.duration).seconds
                let t = try await asset.loadTracks(withMediaType: .video).first
                let dims = try await t?.load(.naturalSize) ?? .zero
                print(String(format: "[exporttest] dims=%.0fx%.0f (expected ~%.0fx%.0f) duration=%.2fs (expected ~%.1fs) size=%dKB",
                             dims.width, dims.height, expectedSize.width, expectedSize.height, dur, expectedDuration, size/1024))
                let dimsOK = abs(dims.width - expectedSize.width) <= 4 && abs(dims.height - expectedSize.height) <= 4
                let durOK = abs(dur - expectedDuration) <= 0.4
                let audioOK = try await asset.loadTracks(withMediaType: .audio).isEmpty != expectsAudio
                if dimsOK && durOK && audioOK && size > 1024 {
                    print("[exporttest] PASS ✅ \(url.path)"); exit(0)
                }
                print("[exporttest] FAIL ❌ (dimsOK=\(dimsOK) durOK=\(durOK) audioOK=\(audioOK))"); exit(6)
            } catch {
                print("[exporttest] FAIL: \(error.localizedDescription)"); exit(6)
            }
        }
    }

    static func validate(_ url: URL) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? Int) ?? 0

        // GIF: validate as an animated image instead of an AV asset.
        if url.pathExtension.lowercased() == "gif" {
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
                let frames = CGImageSourceGetCount(src)
                print(String(format: "[selftest] file=%@ size=%.1fKB gifFrames=%d", url.lastPathComponent, Double(size)/1024.0, frames))
                if frames >= 2 && size > 1024 {
                    print("[selftest] PASS ✅  output: \(url.path)")
                    exit(0)
                }
            }
            print("[selftest] FAIL ❌  (invalid GIF)")
            exit(6)
        }

        let asset = AVURLAsset(url: url)

        Task {
            var ok = true
            var report = ""
            do {
                let duration = try await asset.load(.duration).seconds
                let tracks = try await asset.loadTracks(withMediaType: .video)
                let dims: CGSize = try await tracks.first?.load(.naturalSize) ?? .zero

                report = String(format: "file=%@ size=%.1fKB duration=%.2fs dims=%.0fx%.0f tracks=%d",
                                url.lastPathComponent, Double(size)/1024.0, duration,
                                dims.width, dims.height, tracks.count)
                if tracks.isEmpty { ok = false; report += "  [no video track]" }
                if duration < 0.5 { ok = false; report += "  [duration too short]" }
                if size < 1024 { ok = false; report += "  [file too small]" }
                if dims.width < 2 || dims.height < 2 { ok = false; report += "  [bad dimensions]" }
            } catch {
                ok = false
                report = "validation error: \(error.localizedDescription)"
            }

            print("[selftest] \(report)")
            if ok {
                print("[selftest] PASS ✅  output: \(url.path)")
                exit(0)
            } else {
                print("[selftest] FAIL ❌")
                exit(6)
            }
        }
    }
}
