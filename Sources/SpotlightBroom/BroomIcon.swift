// Copyright (c) 2026 Daniel Bates, BatesAI (https://batesai.org). All rights reserved.
// Licensed under the PolyForm Noncommercial 1.0.0 license plus the BatesAI Commercial Use Addendum. See LICENSE.

import AppKit

/// The broom as a fixed-colour menu bar image. It is NOT a template image, so macOS does not
/// recolour it. The default is a white fill with a thin dark edge, so it stays visible on light
/// and dark menu bars. The app uses a red fill when there are bad findings.
/// Geometry is on an 18 x 18 design grid, origin bottom-left, scaled to the requested size.
enum BroomIcon {
    static func image(fill: NSColor = .white, side: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            draw(in: rect, fill: fill)
            return true
        }
        image.isTemplate = false
        return image
    }

    /// PNG for visual review: `SpotlightBroom --render-icon <path>`. Draws on a light grey background.
    static func pngData(side: CGFloat) -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(white: 0.85, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: side, height: side)).fill()
        draw(in: NSRect(x: 0, y: 0, width: side, height: side), fill: .white)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    static func draw(in rect: NSRect, fill: NSColor = .white) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = rect.width / 18
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: scale, y: scale)

        let top = CGPoint(x: 15.6, y: 16.2)   // end of the handle
        let hub = CGPoint(x: 9.4, y: 8.9)     // where the handle meets the bristles
        let length = hypot(hub.x - top.x, hub.y - top.y)
        let d = CGPoint(x: (hub.x - top.x) / length, y: (hub.y - top.y) / length) // points toward the floor
        let n = CGPoint(x: -d.y, y: d.x)                                        // across the head
        func at(_ base: CGPoint, _ along: CGFloat, _ across: CGFloat) -> CGPoint {
            CGPoint(x: base.x + d.x * along + n.x * across, y: base.y + d.y * along + n.y * across)
        }
        let floorDistance: CGFloat = 6.6

        func handlePath() -> NSBezierPath {
            let path = NSBezierPath()
            path.move(to: top)
            path.line(to: hub)
            path.lineCapStyle = .round
            return path
        }
        // Bristle head: narrow at the ferrule, wide at the floor edge
        func headPath() -> NSBezierPath {
            let path = NSBezierPath()
            path.move(to: at(hub, 0, 1.3))
            path.line(to: at(hub, floorDistance, 3.3))
            path.line(to: at(hub, floorDistance, -3.3))
            path.line(to: at(hub, 0, -1.3))
            path.close()
            return path
        }

        // Pass 1: dark edge, a little wider than the shapes, so the broom reads on a light bar.
        let edge = NSColor(white: 0.1, alpha: 1)
        edge.setStroke()
        edge.setFill()
        let handleEdge = handlePath()
        handleEdge.lineWidth = 2.9
        handleEdge.stroke()
        let headEdge = headPath()
        headEdge.lineWidth = 1.2
        headEdge.lineJoinStyle = .round
        headEdge.fill()
        headEdge.stroke()

        // Pass 2: the fill colour on top of the edge.
        fill.setStroke()
        fill.setFill()
        let handle = handlePath()
        handle.lineWidth = 1.7
        handle.stroke()
        headPath().fill()

        // Pass 3: cut-outs, a ferrule band and two bristle separators, drawn as transparent gaps
        ctx.setBlendMode(.clear)
        ctx.setLineCap(.butt)
        ctx.setLineWidth(0.9)
        // Half-width of the head at a given distance from the hub (linear from 1.3 to 3.3).
        func halfWidth(_ along: CGFloat) -> CGFloat { 1.3 + (3.3 - 1.3) * along / floorDistance }
        // The band spans exactly the head width, so the dark edge stays unbroken.
        let band = [at(hub, 1.0, -halfWidth(1.0)), at(hub, 1.0, halfWidth(1.0))]
        ctx.move(to: band[0])
        ctx.addLine(to: band[1])
        ctx.strokePath()
        for fraction in [-0.45, 0.45] as [CGFloat] {
            let along: CGFloat = 2.2
            ctx.setLineWidth(0.7)
            ctx.move(to: at(hub, along, fraction * halfWidth(along)))
            ctx.addLine(to: at(hub, floorDistance, fraction * 3.3))
            ctx.strokePath()
        }
        ctx.setBlendMode(.normal)
        ctx.restoreGState()
    }
}
