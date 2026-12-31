import AppKit

@main struct IconSet {
    static func main() throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        for size in [16, 32, 128, 256, 512] {
            for scale in 1...2 {
                let pixels = size * scale
                let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                let context = NSGraphicsContext.current!.cgContext
                context.translateBy(x: 0, y: CGFloat(pixels))
                context.scaleBy(x: CGFloat(pixels)/1024, y: -CGFloat(pixels)/1024)
                draw(in: context, small: pixels <= 32)
                NSGraphicsContext.restoreGraphicsState()
                let file = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
                try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(file))
            }
        }
    }

    static func draw(in context: CGContext, small: Bool) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let tile = CGPath(roundedRect: CGRect(x: 96, y: 96, width: 832, height: 832),
                          cornerWidth: 190, cornerHeight: 190, transform: nil)
        context.saveGState()
        context.setShadow(offset: .init(width: 0, height: -12), blur: 22, color: NSColor.black.withAlphaComponent(0.24).cgColor)
        context.addPath(tile)
        context.fillPath()
        context.restoreGState()
        context.addPath(tile)
        context.clip()
        let surface = CGGradient(colorSpace: space, colorComponents: [
            0.16,0.29,0.31,1, 0.066,0.10,0.135,1, 0.025,0.036,0.07,1
        ], locations: [0,0.54,1], count: 3)!
        context.drawLinearGradient(surface, start: .init(x: 224,y: 90), end: .init(x: 655,y: 940),
                                   options: [.drawsBeforeStartLocation,.drawsAfterEndLocation])
        context.addPath(tile)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.17).cgColor)
        context.setLineWidth(12)
        context.strokePath()
        let width: CGFloat = small ? 635 : 558
        let mark = AgentMark().path(in: CGRect(x: 512-width/2, y: 492-width/2, width: width, height: width)).cgPath
        context.addPath(mark)
        context.clip()
        let enamel = CGGradient(colorSpace: space, colorComponents: [
            0.78,1,0.93,1, 0.36,0.96,0.80,1, 0.12,0.77,0.78,1
        ], locations: [0,0.50,1], count: 3)!
        context.drawLinearGradient(enamel, start: .init(x: 400,y: 250), end: .init(x: 690,y: 760),
                                   options: [.drawsBeforeStartLocation,.drawsAfterEndLocation])
    }
}
