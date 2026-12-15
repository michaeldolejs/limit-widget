// Draws the Limit Meter app icon and writes AppIcon.icns next to this file.
// Run once:  swift make-icon.swift   (build.sh then bundles AppIcon.icns)
import AppKit

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}

func draw(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024

    // macOS icon grid: 824 × 824 body, centred, continuous-ish corners
    let body = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(starting: rgb(0x2a2a2d), ending: rgb(0x0c0c0d))!.draw(in: shape, angle: -90)
    rgb(0xffffff, 0.10).setStroke(); shape.lineWidth = 3 * s; shape.stroke()

    // three bars like the widget: Claude (orange), Codex (white), Claude (orange)
    let bars: [(fill: UInt32, track: UInt32, pct: CGFloat)] = [
        (0xd9694a, 0x3b221b, 0.72), (0xffffff, 0x3a3a3c, 0.46), (0xd9694a, 0x3b221b, 0.28),
    ]
    let x = 196 * s, w = 632 * s, h = 150 * s, gap = 46 * s
    var y = body.midY + h * 1.5 + gap - h
    for b in bars {
        let r = NSRect(x: x, y: y, width: w, height: h)
        let track = NSBezierPath(roundedRect: r, xRadius: 46 * s, yRadius: 46 * s)
        rgb(b.track).setFill(); track.fill()
        NSGraphicsContext.saveGraphicsState()
        track.addClip()
        rgb(b.fill).setFill()
        NSRect(x: x, y: y, width: w * b.pct, height: h).fill()
        NSGraphicsContext.restoreGraphicsState()
        y -= h + gap
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let set = dir.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! draw(base * scale).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", dir.appendingPathComponent("AppIcon.icns").path]
try! p.run(); p.waitUntilExit()
try? FileManager.default.copyItem(at: set.appendingPathComponent("icon_512x512@2x.png"), to: dir.appendingPathComponent("AppIcon-preview.png"))
try? FileManager.default.removeItem(at: set)
print("AppIcon.icns hotovo")
