// Renders Resources/AppIcon.icns: a white waveform on a rounded gradient tile.
// Run: swift scripts/make-icon.swift
import AppKit

let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
let inset: CGFloat = 100  // macOS icon grid leaves a margin around the tile
let tile = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let path = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
NSGradient(colors: [
    NSColor(calibratedRed: 0.42, green: 0.36, blue: 0.95, alpha: 1),
    NSColor(calibratedRed: 0.16, green: 0.12, blue: 0.45, alpha: 1),
])!.draw(in: path, angle: -90)

// Waveform bars, symmetric around the centre.
let heights: [CGFloat] = [0.22, 0.48, 0.78, 0.40, 0.62, 0.30, 0.16]
let barWidth: CGFloat = 54, gap: CGFloat = 40
let total = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
var x = (size - total) / 2
NSColor.white.setFill()
for h in heights {
    let barHeight = tile.height * h
    let rect = NSRect(x: x, y: (size - barHeight) / 2, width: barWidth, height: barHeight)
    NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
    x += barWidth + gap
}
image.unlockFocus()

let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
let png = rep.representation(using: .png, properties: [:])!
let fm = FileManager.default
let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
let master = iconset.appendingPathComponent("master.png")
try png.write(to: master)

func run(_ tool: String, _ args: [String]) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    try! p.run()
    p.waitUntilExit()
}
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let px = String(base * scale)
        run("/usr/bin/sips", ["-z", px, px, master.path, "--out", iconset.appendingPathComponent(name).path])
    }
}
try fm.removeItem(at: master)
run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"])
print("Wrote Resources/AppIcon.icns")
