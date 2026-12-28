import AppKit

/// The app icon's cube (app/icon.svg) for the menu bar: a template image, so macOS colors it and the faces differ in opacity.
enum MenuIcon {
    @MainActor static let image: NSImage = {
        let side = 18.0, scale = 8.5 / 300
        func shape(_ points: [(Double, Double)]) -> NSBezierPath {
            let p = NSBezierPath()
            for (i, c) in points.enumerated() {
                let at = NSPoint(x: side / 2 + c.0 * scale, y: side / 2 + c.1 * scale)
                if i == 0 { p.move(to: at) } else { p.line(to: at) }
            }
            p.close()
            return p
        }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { _ in
            NSColor.black.withAlphaComponent(0.55).setFill()
            shape([(0, -300), (260, -150), (0, 0), (-260, -150)]).fill()
            NSColor.black.withAlphaComponent(0.8).setFill()
            shape([(-260, -150), (0, 0), (0, 300), (-260, 150)]).fill()
            NSColor.black.setFill()
            shape([(260, -150), (260, 150), (0, 300), (0, 0)]).fill()
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            let play = shape([(-80, -135), (-80, 135), (150, 0)])
            play.lineJoinStyle = .round
            play.lineWidth = 1
            play.fill()
            play.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
