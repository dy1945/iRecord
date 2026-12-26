import CoreGraphics

public enum DisplayGeometry {
    /// Index of the display showing most of `rect`, or nil when none shows any.
    /// All rectangles share one coordinate space.
    public static func mostOverlapping(_ rect: CGRect, among displays: [CGRect]) -> Int? {
        let areas = displays.map { display -> CGFloat in
            let part = display.intersection(rect)
            return part.isNull ? 0 : part.width * part.height
        }
        guard let best = areas.max(), best > 0 else { return nil }
        return areas.firstIndex(of: best)
    }
}
