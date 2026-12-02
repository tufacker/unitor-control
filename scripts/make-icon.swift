// Draws the app icon (a MIDI DIN socket with a routing accent) and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
import AppKit

let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// Background: the macOS icon grid's rounded square, dark slate gradient.
let inset: CGFloat = 100, body = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let squircle = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
ctx.saveGState()
squircle.addClip()
NSGradient(starting: NSColor(calibratedRed: 0.20, green: 0.23, blue: 0.27, alpha: 1),
           ending: NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 1))!.draw(in: body, angle: -90)
ctx.restoreGState()

let center = CGPoint(x: size / 2, y: size / 2 + 20)

// Routing accent: an orange arc above the socket, like a signal path.
let arc = NSBezierPath()
arc.appendArc(withCenter: center, radius: 330, startAngle: 200, endAngle: -20, clockwise: true)
arc.lineWidth = 34
arc.lineCapStyle = .round
NSColor(calibratedRed: 1.0, green: 0.61, blue: 0.22, alpha: 1).setStroke()
arc.stroke()

// The socket: metal ring, dark face, five pins on the 180° DIN pattern, and the key notch.
let ring = NSBezierPath(ovalIn: CGRect(x: center.x - 240, y: center.y - 240, width: 480, height: 480))
NSGradient(starting: NSColor(calibratedWhite: 0.92, alpha: 1), ending: NSColor(calibratedWhite: 0.62, alpha: 1))!.draw(in: ring, angle: -90)
let face = NSBezierPath(ovalIn: CGRect(x: center.x - 190, y: center.y - 190, width: 380, height: 380))
NSColor(calibratedWhite: 0.10, alpha: 1).setFill()
face.fill()
let notch = NSBezierPath(roundedRect: CGRect(x: center.x - 34, y: center.y - 205, width: 68, height: 70), xRadius: 14, yRadius: 14)
NSColor(calibratedWhite: 0.78, alpha: 1).setFill()
notch.fill()
for angle in stride(from: 0.0, through: 180.0, by: 45.0) {
    let a = angle * .pi / 180
    let p = CGPoint(x: center.x + cos(a) * 120, y: center.y + sin(a) * 120 - 10)
    let pin = NSBezierPath(ovalIn: CGRect(x: p.x - 30, y: p.y - 30, width: 60, height: 60))
    NSColor(calibratedWhite: 0.85, alpha: 1).setFill()
    pin.fill()
}
let middle = NSBezierPath(ovalIn: CGRect(x: center.x - 30, y: center.y - 30 - 60, width: 60, height: 60))
NSColor(calibratedRed: 1.0, green: 0.61, blue: 0.22, alpha: 1).setFill()
middle.fill()
image.unlockFocus()

// Write an iconset and convert it.
let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath)
let iconset = root.appendingPathComponent(".build/AppIcon.iconset")
try? fm.removeItem(at: iconset)          // our own build folder only
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for (pixels, name) in [(16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"), (128, "128x128"),
                       (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"), (512, "512x512"), (1024, "512x512@2x")] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent("icon_\(name).png"))
}
try fm.createDirectory(at: root.appendingPathComponent("Resources"), withIntermediateDirectories: true)
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try task.run(); task.waitUntilExit()
try image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }?
    .write(to: root.appendingPathComponent("docs/images/icon.png"))
print(task.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns and docs/images/icon.png" : "iconutil failed")
