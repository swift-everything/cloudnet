#if os(macOS)
import AppKit

/// The open note in AppIcon.icon, drawn as a template for the menu bar.
enum MenuBarIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: bounds.midX, y: bounds.midY)
            context.scaleBy(x: 0.095, y: 0.095)
            context.translateBy(x: -129, y: -126.5)
            context.move(to: CGPoint(x: 150, y: 161))
            context.addCurve(to: CGPoint(x: 90, y: 209), control1: CGPoint(x: 150, y: 184), control2: CGPoint(x: 120, y: 209))
            context.addCurve(to: CGPoint(x: 60, y: 184), control1: CGPoint(x: 72, y: 209), control2: CGPoint(x: 60, y: 200))
            context.addCurve(to: CGPoint(x: 120, y: 136), control1: CGPoint(x: 60, y: 161), control2: CGPoint(x: 90, y: 136))
            context.addQuadCurve(to: CGPoint(x: 130, y: 137), control: CGPoint(x: 125, y: 136))
            context.addLine(to: CGPoint(x: 130, y: 54))
            context.addCurve(to: CGPoint(x: 146, y: 46), control1: CGPoint(x: 130, y: 44), control2: CGPoint(x: 137, y: 41))
            context.addCurve(to: CGPoint(x: 198, y: 94), control1: CGPoint(x: 168, y: 63), control2: CGPoint(x: 198, y: 70))
            context.addCurve(to: CGPoint(x: 175, y: 127), control1: CGPoint(x: 198, y: 107), control2: CGPoint(x: 190, y: 119))
            context.addCurve(to: CGPoint(x: 171, y: 122), control1: CGPoint(x: 171, y: 129), control2: CGPoint(x: 168, y: 126))
            context.addCurve(to: CGPoint(x: 150, y: 74), control1: CGPoint(x: 190, y: 100), control2: CGPoint(x: 181, y: 87))
            context.closePath()
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = AppVersionInfo.name
        return image
    }()
}
#endif
