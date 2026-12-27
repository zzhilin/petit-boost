import AppKit

/// The app icon, drawn here so that no picture file is needed: a small planet with a ring, on its way up.
enum Icon {
    /// Only the planet, for the panel of the app itself.
    static func planet(points: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: points, height: points), flipped: false) { rect in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.translateBy(x: rect.midX, y: rect.midY)
            c.scaleBy(x: 1.45, y: 1.45)
            c.translateBy(x: -rect.midX, y: -rect.midY)
            draw(c, rect.width, tile: false)
            return true
        }
    }

    static func petitMac(_ places: Places, points: CGFloat) -> NSImage {
        // also for a stand-in home: it is only a picture
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Known.petitMacID) else {
            return planet(points: points)
        }
        let image = NSWorkspace.shared.icon(forFile: app.path)
        image.size = NSSize(width: points, height: points)
        return image
    }

    /// Draws on a square of `side`, following Apple's grid: a rounded square of 824 on a canvas of 1024.
    static func draw(_ c: CGContext, _ side: CGFloat, tile withTile: Bool = true) {
        let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
        func color(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
            CGColor(
                srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: a)
        }
        func fade(_ colors: [CGColor], _ at: [CGFloat]) -> CGGradient {
            CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: at)!
        }
        c.saveGState()
        defer { c.restoreGState() }
        c.scaleBy(x: side / 1024, y: side / 1024)

        if withTile {
            let tile = CGPath(
                roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186,
                transform: nil)
            c.saveGState()
            c.setShadow(
                offset: CGSize(width: 0, height: -10 * side / 1024), blur: 24 * side / 1024, color: color(0x000000, 0.3)
            )
            c.addPath(tile)
            c.setFillColor(color(0x4A5BD8))
            c.fillPath()
            c.restoreGState()

            c.addPath(tile)
            c.clip()
            c.drawLinearGradient(
                fade([color(0x7FD3F7), color(0x5B7BEA), color(0x4B45B8)], [0, 0.55, 1]), start: CGPoint(x: 512, y: 924),
                end: CGPoint(x: 512, y: 100), options: [])
            for (x, y, r, a) in [
                (250, 780, 9, 0.9), (330, 850, 6, 0.7), (800, 300, 8, 0.7), (720, 190, 6, 0.5), (210, 470, 6, 0.6),
                (840, 560, 6, 0.6),
            ] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
                c.setFillColor(color(0xFFFFFF, a))
                c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            }
        }

        let middle = CGPoint(x: 512, y: 512)
        let r: CGFloat = 208
        func ring(front: Bool) {  // all of it first, then the half in front of the planet once more
            c.saveGState()
            c.translateBy(x: middle.x, y: middle.y)
            c.rotate(by: 0.42)
            if front { c.clip(to: CGRect(x: -500, y: -500, width: 1000, height: 500)) }
            c.setStrokeColor(color(0xFFF1CC))
            c.setLineWidth(36)
            c.strokeEllipse(in: CGRect(x: -336, y: -92, width: 672, height: 184))
            c.restoreGState()
        }
        ring(front: false)
        c.saveGState()
        let planet = CGRect(x: middle.x - r, y: middle.y - r, width: 2 * r, height: 2 * r)
        c.addEllipse(in: planet)
        c.clip()
        c.drawRadialGradient(
            fade([color(0xFFE9A8), color(0xFFC36B), color(0xF28A5B)], [0, 0.6, 1]),
            startCenter: CGPoint(x: 440, y: 600), startRadius: 0, endCenter: CGPoint(x: 480, y: 550), endRadius: 290,
            options: [.drawsAfterEndLocation])
        c.restoreGState()
        // An upward arrow head on the planet: a little faster.
        c.setStrokeColor(color(0xFFFFFF))
        c.setLineWidth(40)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        for y in [580, 496] as [CGFloat] {
            c.move(to: CGPoint(x: 436, y: y))
            c.addLine(to: CGPoint(x: 512, y: y + 72))
            c.addLine(to: CGPoint(x: 588, y: y))
            c.strokePath()
        }
        ring(front: true)
    }

    /// Writes all sizes macOS wants, for iconutil.
    static func writeSet(to folder: String) throws {
        try makeFolder(folder)
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let n = size * scale
                guard
                    let c = CGContext(
                        data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { throw Trouble("The icon could not be drawn.") }
                draw(c, CGFloat(n))
                guard let image = c.makeImage(),
                    let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else { throw Trouble("The icon could not be drawn.") }
                try png.write(to: URL(fileURLWithPath: "\(folder)/icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
            }
        }
    }
}
