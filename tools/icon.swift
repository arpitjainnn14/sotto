// Draws icon.svg at every size a Mac app icon needs. Usage: icon icon.svg out.iconset
import AppKit
let svg = NSImage(contentsOfFile: CommandLine.arguments[1])!, out = CommandLine.arguments[2]
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for s in [16, 32, 128, 256, 512] { for k in [1, 2] {
    let p = s * k
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: p, pixelsHigh: p, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    svg.draw(in: NSRect(x: 0, y: 0, width: p, height: p))
    try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s)\(k == 2 ? "@2x" : "").png"))
} }
