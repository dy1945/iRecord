import CoreGraphics

/// Works out how a selection is assembled from one or more frozen displays,
/// each with its own pixel scale. Pure geometry, so it is testable without a
/// screen.
public struct ScreenshotCropLayout: Equatable, Sendable {
    public struct Display: Sendable {
        /// Global Cocoa frame (bottom-left origin), in points.
        public var frame: CGRect
        /// Pixels per point.
        public var scale: CGFloat
        public init(frame: CGRect, scale: CGFloat) { self.frame = frame; self.scale = scale }
    }

    public struct Piece: Equatable, Sendable {
        /// Index into the `displays` passed to `make`.
        public var display: Int
        /// Region of the display's image, in its pixels (top-left origin).
        public var source: CGRect
        /// Where it goes in the output bitmap, in pixels (bottom-left origin,
        /// as CGContext draws).
        public var destination: CGRect
    }

    public var width: Int
    public var height: Int
    public var pieces: [Piece]

    /// Output uses the highest scale among the displays the selection touches,
    /// so no display loses detail. Nil when it touches none.
    public static func make(selection: CGRect, displays: [Display]) -> ScreenshotCropLayout? {
        let hits = displays.enumerated().compactMap { index, display -> (Int, Display, CGRect)? in
            let part = display.frame.intersection(selection)
            guard !part.isNull, part.width > 0, part.height > 0 else { return nil }
            return (index, display, part)
        }
        guard let scale = hits.map({ $0.1.scale }).max(), scale > 0 else { return nil }
        let width = Int((selection.width * scale).rounded())
        let height = Int((selection.height * scale).rounded())
        guard width > 0, height > 0 else { return nil }

        let pieces = hits.map { index, display, part in
            Piece(display: index,
                  source: pixelRect(x: part.minX - display.frame.minX,
                                    y: display.frame.maxY - part.maxY,
                                    size: part.size, scale: display.scale),
                  destination: pixelRect(x: part.minX - selection.minX,
                                         y: part.minY - selection.minY,
                                         size: part.size, scale: scale))
        }
        return ScreenshotCropLayout(width: width, height: height, pieces: pieces)
    }

    private static func pixelRect(x: CGFloat, y: CGFloat, size: CGSize, scale: CGFloat) -> CGRect {
        CGRect(x: (x * scale).rounded(), y: (y * scale).rounded(),
               width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }
}
