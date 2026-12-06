import AppKit

// A test feature: every saved video opens on a cartoon puppy for two seconds, silent, then the video as it was. It's off
// unless turned on with `defaults write local.screen-stitch dogIntro -bool true` and a relaunch.
enum DogIntro {
    static let key = "dogIntro"

    // Goes ahead of an export's items like any title card. It's known by its id, so it's drawn as the dog.
    static let card = TitleCard(text: "", duration: 2)

    static func isDog(_ card: TitleCard) -> Bool {
        card.id == Self.card.id
    }

    // Joining copies the clips as they are, so it can't open on the dog.
    static func leading(_ items: [SessionItem], joins: Bool, on: Bool) -> [SessionItem] {
        on && !joins ? [.card(card)] + items : items
    }

    // A puppy's head and shoulders on a sky-blue background, at the video's size. It's drawn on a 1000-point square
    // fitted to the short side, and its shoulders run off the bottom edge.
    static func png(width: Int, height: Int) -> Data? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let cg = context.cgContext
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        let sky = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                             colors: [color(0xBFE3FF), color(0xEAF6FF)] as CFArray, locations: [0, 1])!
        cg.drawLinearGradient(sky, start: CGPoint(x: 0, y: canvas.maxY), end: .zero, options: [])
        let scale = min(canvas.width, canvas.height) / 1000
        // A tall video puts the square at the bottom, so the shoulders still end at the edge.
        cg.translateBy(x: canvas.midX, y: min(canvas.midY, 500 * scale))
        cg.scaleBy(x: scale, y: scale)
        // Far enough, in the square's points, to pass the bottom edge of any video.
        let reach = max(canvas.width, canvas.height) / scale
        drawPuppy(cg, reach: reach)
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }

    private static let fur = color(0xF4C48F)
    private static let darkFur = color(0xA8693F)
    private static let cream = color(0xFFF3E2)
    private static let ink = color(0x4A2E22)
    private static let blush = color(0xFF8FA6, alpha: 0.45)
    private static let tongue = color(0xFF8C9E)
    private static let collar = color(0xE9505E)
    private static let gold = color(0xFFC93C)
    private static let heart = color(0xFF7A93)
    private static let outline: CGFloat = 11

    // y points up, with the origin in the middle of the square.
    private static func drawPuppy(_ cg: CGContext, reach: CGFloat) {
        cg.setLineJoin(.round)
        cg.setLineCap(.round)

        // A soft glow behind the head.
        cg.setFillColor(color(0xFFFFFF, alpha: 0.45))
        cg.fillEllipse(in: CGRect(x: -430, y: -360, width: 860, height: 860))

        for (center, size, angle) in [(CGPoint(x: 345, y: 270), 78.0, -0.25), (CGPoint(x: -370, y: 330), 56.0, 0.3),
                                      (CGPoint(x: 400, y: 70), 40.0, -0.4), (CGPoint(x: -420, y: -60), 34.0, 0.2)] {
            cg.saveGState()
            cg.translateBy(x: center.x, y: center.y)
            cg.rotate(by: angle)
            shape(cg, heartPath(size: size), fill: heart, lineWidth: 0)
            cg.restoreGState()
        }

        // Shoulders, with a cream chest and a collar, under the head.
        let body = CGPath(roundedRect: CGRect(x: -330, y: -reach, width: 660, height: reach - 120),
                          cornerWidth: 300, cornerHeight: 230, transform: nil)
        shape(cg, body, fill: fur)
        cg.saveGState()
        cg.addPath(body)
        cg.clip()
        cg.setFillColor(cream)
        cg.fillEllipse(in: CGRect(x: -140, y: -560, width: 280, height: 420))
        let band = CGMutablePath()
        band.move(to: CGPoint(x: -330, y: -150))
        band.addQuadCurve(to: CGPoint(x: 330, y: -150), control: CGPoint(x: 0, y: -290))
        cg.addPath(band)
        cg.setStrokeColor(ink)
        cg.setLineWidth(50 + outline * 2)
        cg.strokePath()
        cg.addPath(band)
        cg.setStrokeColor(collar)
        cg.setLineWidth(50)
        cg.strokePath()
        cg.restoreGState()
        cg.addPath(body)
        cg.setStrokeColor(ink)
        cg.setLineWidth(outline)
        cg.strokePath()

        // A heart-shaped tag on the collar.
        cg.saveGState()
        cg.translateBy(x: 0, y: -275)
        shape(cg, heartPath(size: 84), fill: gold)
        cg.setFillColor(color(0xFFFFFF, alpha: 0.6))
        cg.fillEllipse(in: CGRect(x: -26, y: 2, width: 16, height: 11))
        cg.restoreGState()

        let head = CGPath(ellipseIn: CGRect(x: -265, y: -170, width: 530, height: 480), transform: nil)
        shape(cg, head, fill: fur)
        // Two wisps of hair on top.
        let wisps = CGMutablePath()
        wisps.move(to: CGPoint(x: -12, y: 306))
        wisps.addQuadCurve(to: CGPoint(x: -36, y: 350), control: CGPoint(x: -10, y: 340))
        wisps.move(to: CGPoint(x: 10, y: 308))
        wisps.addQuadCurve(to: CGPoint(x: 26, y: 356), control: CGPoint(x: 28, y: 330))
        cg.addPath(wisps)
        cg.setStrokeColor(ink)
        cg.setLineWidth(outline)
        cg.strokePath()

        // A dark patch round one eye, kept inside the head.
        cg.saveGState()
        cg.addPath(head)
        cg.clip()
        cg.translateBy(x: 122, y: 118)
        cg.rotate(by: 0.35)
        cg.setFillColor(darkFur)
        cg.fillEllipse(in: CGRect(x: -82, y: -72, width: 164, height: 144))
        cg.restoreGState()

        // Muzzle, cheeks and eyes.
        shape(cg, CGPath(ellipseIn: CGRect(x: -138, y: -142, width: 276, height: 200), transform: nil), fill: cream,
              lineWidth: 0)
        cg.setFillColor(blush)
        for x in [-178.0, 112.0] {
            cg.fillEllipse(in: CGRect(x: x, y: -40, width: 66, height: 38))
        }
        for x in [-108.0, 108.0] {
            cg.setFillColor(ink)
            cg.fillEllipse(in: CGRect(x: x - 38, y: 64, width: 76, height: 92))
            cg.setFillColor(.white)
            cg.fillEllipse(in: CGRect(x: x - 2, y: 112, width: 28, height: 28))
            cg.fillEllipse(in: CGRect(x: x - 26, y: 80, width: 13, height: 13))
        }

        // A tongue poking out under the mouth, which hides its top.
        let mouth = CGMutablePath()
        mouth.move(to: CGPoint(x: -58, y: -40))
        mouth.addCurve(to: CGPoint(x: 0, y: -46), control1: CGPoint(x: -50, y: -78), control2: CGPoint(x: -10, y: -80))
        mouth.addCurve(to: CGPoint(x: 58, y: -40), control1: CGPoint(x: 10, y: -80), control2: CGPoint(x: 50, y: -78))
        cg.saveGState()
        let below = mouth.mutableCopy()!
        below.addLine(to: CGPoint(x: 58, y: -200))
        below.addLine(to: CGPoint(x: -58, y: -200))
        below.closeSubpath()
        cg.addPath(below)
        cg.clip()
        let lick = CGMutablePath()
        lick.move(to: CGPoint(x: -28, y: -40))
        lick.addLine(to: CGPoint(x: -28, y: -90))
        lick.addCurve(to: CGPoint(x: 0, y: -126), control1: CGPoint(x: -28, y: -112), control2: CGPoint(x: -16, y: -126))
        lick.addCurve(to: CGPoint(x: 28, y: -90), control1: CGPoint(x: 16, y: -126), control2: CGPoint(x: 28, y: -112))
        lick.addLine(to: CGPoint(x: 28, y: -40))
        cg.addPath(lick)
        cg.setFillColor(tongue)
        cg.fillPath()
        cg.addPath(lick)
        cg.setStrokeColor(ink)
        cg.setLineWidth(8)
        cg.strokePath()
        cg.setStrokeColor(color(0xE0607A))
        cg.setLineWidth(6)
        cg.move(to: CGPoint(x: 0, y: -82))
        cg.addLine(to: CGPoint(x: 0, y: -104))
        cg.strokePath()
        cg.restoreGState()
        mouth.move(to: CGPoint(x: 0, y: -4))
        mouth.addLine(to: CGPoint(x: 0, y: -46))
        cg.addPath(mouth)
        cg.setStrokeColor(ink)
        cg.setLineWidth(9)
        cg.strokePath()

        let nose = CGMutablePath()
        nose.move(to: CGPoint(x: 0, y: -14))
        nose.addCurve(to: CGPoint(x: -52, y: 34), control1: CGPoint(x: -28, y: -12), control2: CGPoint(x: -54, y: 10))
        nose.addCurve(to: CGPoint(x: 0, y: 58), control1: CGPoint(x: -50, y: 54), control2: CGPoint(x: -26, y: 58))
        nose.addCurve(to: CGPoint(x: 52, y: 34), control1: CGPoint(x: 26, y: 58), control2: CGPoint(x: 50, y: 54))
        nose.addCurve(to: CGPoint(x: 0, y: -14), control1: CGPoint(x: 54, y: 10), control2: CGPoint(x: 28, y: -12))
        shape(cg, nose, fill: ink, lineWidth: 0)
        cg.setFillColor(color(0xFFFFFF, alpha: 0.55))
        cg.fillEllipse(in: CGRect(x: -26, y: 34, width: 26, height: 12))

        // Floppy ears hanging over the sides of the head.
        let ear = CGMutablePath()
        ear.move(to: CGPoint(x: -150, y: 282))
        ear.addCurve(to: CGPoint(x: -330, y: -10), control1: CGPoint(x: -280, y: 330), control2: CGPoint(x: -390, y: 160))
        ear.addCurve(to: CGPoint(x: -226, y: -40), control1: CGPoint(x: -310, y: -82), control2: CGPoint(x: -240, y: -88))
        ear.addCurve(to: CGPoint(x: -150, y: 282), control1: CGPoint(x: -232, y: 70), control2: CGPoint(x: -214, y: 220))
        ear.closeSubpath()
        shape(cg, ear, fill: darkFur)
        var mirror = CGAffineTransform(scaleX: -1, y: 1)
        if let right = ear.copy(using: &mirror) {
            shape(cg, right, fill: darkFur)
        }
    }

    private static func shape(_ cg: CGContext, _ path: CGPath, fill: CGColor, lineWidth: CGFloat = outline) {
        cg.addPath(path)
        cg.setFillColor(fill)
        cg.fillPath()
        guard lineWidth > 0 else { return }
        cg.addPath(path)
        cg.setStrokeColor(ink)
        cg.setLineWidth(lineWidth)
        cg.strokePath()
    }

    // Centered on the origin, `size` across.
    private static func heartPath(size: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let s = size
        path.move(to: CGPoint(x: 0, y: -0.45 * s))
        path.addCurve(to: CGPoint(x: -0.5 * s, y: 0.12 * s), control1: CGPoint(x: -0.22 * s, y: -0.26 * s),
                      control2: CGPoint(x: -0.5 * s, y: -0.08 * s))
        path.addCurve(to: CGPoint(x: 0, y: 0.28 * s), control1: CGPoint(x: -0.5 * s, y: 0.48 * s),
                      control2: CGPoint(x: -0.08 * s, y: 0.52 * s))
        path.addCurve(to: CGPoint(x: 0.5 * s, y: 0.12 * s), control1: CGPoint(x: 0.08 * s, y: 0.52 * s),
                      control2: CGPoint(x: 0.5 * s, y: 0.48 * s))
        path.addCurve(to: CGPoint(x: 0, y: -0.45 * s), control1: CGPoint(x: 0.5 * s, y: -0.08 * s),
                      control2: CGPoint(x: 0.22 * s, y: -0.26 * s))
        path.closeSubpath()
        return path
    }

    private static func color(_ hex: Int, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
