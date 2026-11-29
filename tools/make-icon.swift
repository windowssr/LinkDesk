import AppKit
import Foundation
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for pixels in [16, 32, 64, 128, 256, 512, 1024] {
    let size = CGFloat(pixels)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let scale = size / 1024
    let transform = AffineTransform(scale: scale)
    (transform as NSAffineTransform).concat()
    let bg = NSBezierPath(roundedRect: NSRect(x: 70, y: 70, width: 884, height: 884), xRadius: 200, yRadius: 200)
    NSColor(red: 0.04, green: 0.45, blue: 0.39, alpha: 1).setFill()
    bg.fill()
    NSColor.white.setStroke()
    let monitor = NSBezierPath(roundedRect: NSRect(x: 220, y: 376, width: 480, height: 330), xRadius: 36, yRadius: 36)
    monitor.lineWidth = 35
    monitor.stroke()
    let stand = NSBezierPath()
    stand.move(to: NSPoint(x: 410, y: 376)); stand.line(to: NSPoint(x: 410, y: 286))
    stand.move(to: NSPoint(x: 332, y: 286)); stand.line(to: NSPoint(x: 488, y: 286))
    stand.lineWidth = 35; stand.lineCapStyle = .round; stand.stroke()
    let phoneRect = NSRect(x: 576, y: 264, width: 218, height: 350)
    let phone = NSBezierPath(roundedRect: phoneRect, xRadius: 35, yRadius: 35)
    NSColor(red: 0.69, green: 0.9, blue: 0.8, alpha: 1).setFill(); phone.fill()
    NSColor(red: 0.04, green: 0.45, blue: 0.39, alpha: 1).setStroke()
    phone.lineWidth = 22; phone.stroke()
    let notch = NSBezierPath(roundedRect: NSRect(x: 646, y: 566, width: 78, height: 12), xRadius: 6, yRadius: 6)
    NSColor(red: 0.04, green: 0.45, blue: 0.39, alpha: 1).setFill(); notch.fill()
    NSGraphicsContext.restoreGraphicsState()
    let data = rep.representation(using: .png, properties: [:])!
    let filename: String
    switch pixels {
    case 16: filename = "icon_16x16.png"
    case 32: filename = "icon_16x16@2x.png"
    case 64: filename = "icon_32x32@2x.png"
    case 128: filename = "icon_128x128.png"
    case 256: filename = "icon_128x128@2x.png"
    case 512: filename = "icon_256x256@2x.png"
    default: filename = "icon_512x512@2x.png"
    }
    try data.write(to: directory.appendingPathComponent(filename))
    if pixels == 32 { try data.write(to: directory.appendingPathComponent("icon_32x32.png")) }
    if pixels == 256 { try data.write(to: directory.appendingPathComponent("icon_256x256.png")) }
    if pixels == 512 { try data.write(to: directory.appendingPathComponent("icon_512x512.png")) }
}
