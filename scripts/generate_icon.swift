import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let factor = CGFloat(pixels) / 1024
        let transform = NSAffineTransform(); transform.scale(by: factor); transform.concat()
        let tile = NSBezierPath(roundedRect: NSRect(x: 52, y: 52, width: 920, height: 920), xRadius: 210, yRadius: 210)
        NSGradient(starting: NSColor(calibratedRed: 0.08, green: 0.55, blue: 0.91, alpha: 1),
                   ending: NSColor(calibratedRed: 0.08, green: 0.28, blue: 0.69, alpha: 1))!.draw(in: tile, angle: -65)
        // One cloud, one flowing arrow: no external bitmap assets or embedded account data.
        let cloud = NSBezierPath()
        cloud.move(to: NSPoint(x: 288, y: 350))
        cloud.curve(to: NSPoint(x: 238, y: 588), controlPoint1: NSPoint(x: 145, y: 355), controlPoint2: NSPoint(x: 122, y: 555))
        cloud.curve(to: NSPoint(x: 563, y: 708), controlPoint1: NSPoint(x: 242, y: 784), controlPoint2: NSPoint(x: 489, y: 817))
        cloud.curve(to: NSPoint(x: 800, y: 535), controlPoint1: NSPoint(x: 733, y: 762), controlPoint2: NSPoint(x: 835, y: 672))
        cloud.curve(to: NSPoint(x: 746, y: 350), controlPoint1: NSPoint(x: 920, y: 457), controlPoint2: NSPoint(x: 862, y: 350))
        cloud.close(); NSColor.white.withAlphaComponent(0.96).setFill(); cloud.fill()
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: 318, y: 460)); arrow.line(to: NSPoint(x: 689, y: 460))
        arrow.move(to: NSPoint(x: 591, y: 552)); arrow.line(to: NSPoint(x: 689, y: 460)); arrow.line(to: NSPoint(x: 591, y: 368))
        arrow.lineWidth = 54; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
        NSColor(calibratedRed: 0.08, green: 0.43, blue: 0.8, alpha: 1).setStroke(); arrow.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
