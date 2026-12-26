import AppKit
import CoreGraphics
import ScreenCaptureKit
import ControlProtocol

/// Still-image screen capture for the screenshot feature.
///
/// Screen flow overview (mirrors iShot): entering screenshot mode first freezes
/// the screen — every display is captured once up front — and the selection
/// overlay shows that frozen frame. Region capture is then a crop of the frozen
/// pixels, so pinned screenshots (pin windows) naturally appear in subsequent
/// captures ("二次截屏"). The freeze uses a CGWindowList display composite,
/// which — unlike SCScreenshotManager — includes transient UI such as open
/// dropdown menus, so a menu can be captured while it is open.
enum ScreenshotCapture {

    /// One frozen display: its CG image (native pixels) and Cocoa global frame.
    struct FrozenDisplay {
        let displayID: CGDirectDisplayID
        let image: CGImage
        /// Global Cocoa frame (bottom-left origin) of the display.
        let frame: CGRect
        /// Pixels-per-point of `image` relative to `frame`.
        var scale: CGFloat { CGFloat(image.width) / frame.width }
    }

    /// Captures every connected display once.
    static func freezeDisplays() async throws -> [FrozenDisplay] {
        let displays = ScreenInfo.displays()
        guard !displays.isEmpty else { throw CaptureError.noDisplays }
        return try freezeWithWindowList(displays)
    }

    /// Live-captures a global Cocoa rect right now (used by scrolling capture,
    /// where the screen keeps changing under a fixed rectangle).
    static func capture(globalRect: CGRect) -> CGImage? {
        let q = quartzRect(from: globalRect)
        return CGWindowListCreateImage(q, .optionOnScreenOnly, kCGNullWindowID,
                                       [.bestResolution, .boundsIgnoreFraming])
    }

    /// Like `capture(globalRect:)`, but leaves out iRecord's own windows (the
    /// scrolling HUD / live preview, and the selection overlay while it is
    /// still fading out). Those sit still while the content scrolls, so if
    /// they overlap the region they break frame matching and get stitched
    /// into the long image over and over.
    static func captureExcludingOwnWindows(globalRect: CGRect) -> CGImage? {
        let q = quartzRect(from: globalRect)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        else { return capture(globalRect: globalRect) }

        let ids: [CGWindowID] = list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value != ownPID,
                  let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.intersects(q) else { return nil }
            return number
        }
        guard !ids.isEmpty else { return nil }

        // CGWindowListCreateImageFromArray wants a CFArray of raw CGWindowIDs.
        let pointers = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        let array = pointers.withUnsafeBufferPointer {
            CFArrayCreate(kCFAllocatorDefault, UnsafeMutablePointer(mutating: $0.baseAddress), ids.count, nil)
        }
        guard let array else { return nil }
        return CGImage(windowListFromArrayScreenBounds: q, windowArray: array,
                       imageOption: [.bestResolution, .boundsIgnoreFraming])
    }

    /// Crops a global Cocoa rect out of the frozen displays. Returns nil when
    /// the rect does not intersect any frozen display.
    static func crop(globalRect: CGRect, from frozen: [FrozenDisplay]) -> CGImage? {
        guard let layout = ScreenshotCropLayout.make(
                selection: globalRect,
                displays: frozen.map { .init(frame: $0.frame, scale: $0.scale) }),
              let ctx = CGContext(data: nil, width: layout.width, height: layout.height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }

        // Only matters where a lower-resolution display is scaled up to match.
        ctx.interpolationQuality = .high
        var drew = false
        for piece in layout.pieces {
            guard let image = frozen[piece.display].image.cropping(to: piece.source) else { continue }
            ctx.draw(image, in: piece.destination)
            drew = true
        }
        return drew ? ctx.makeImage() : nil
    }

    enum CaptureError: Error, LocalizedError {
        case noDisplays
        case captureFailed
        var errorDescription: String? {
            switch self {
            case .noDisplays: return "No displays available to capture."
            case .captureFailed: return "Screen capture failed. Check Screen Recording permission."
            }
        }
    }

    // MARK: - Backends

    /// Full-display composite via CGWindowListCreateImage: everything the
    /// WindowServer draws for the display, including open menus and popovers
    /// (SCScreenshotManager's display filter omits those transient windows).
    private static func freezeWithWindowList(_ displays: [DisplayInfo]) throws -> [FrozenDisplay] {
        var result: [FrozenDisplay] = []
        for d in displays {
            let rect = quartzRect(from: d.frame)
            if let img = CGWindowListCreateImage(rect, .optionOnScreenOnly, kCGNullWindowID,
                                                 [.bestResolution, .boundsIgnoreFraming]) {
                result.append(FrozenDisplay(displayID: d.id, image: img, frame: d.frame))
            }
        }
        if result.isEmpty { throw CaptureError.captureFailed }
        return result
    }

    // MARK: - Coordinates

    /// Global Cocoa (bottom-left origin) → Quartz display coordinates
    /// (top-left origin at the primary display), for CGWindowListCreateImage.
    static func quartzRect(from cocoa: CGRect) -> CGRect {
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: cocoa.origin.x,
                      y: primaryH - cocoa.origin.y - cocoa.height,
                      width: cocoa.width, height: cocoa.height)
    }

    /// Quartz → global Cocoa.
    static func cocoaRect(from quartz: CGRect) -> CGRect {
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: quartz.origin.x,
                      y: primaryH - quartz.origin.y - quartz.height,
                      width: quartz.width, height: quartz.height)
    }
}
