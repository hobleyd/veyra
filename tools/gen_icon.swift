// Draws the app icon: `swift tools/gen_icon.swift App/Assets.xcassets/AppIcon.appiconset/icon-1024.png`
//
// An equaliser whose bars dip to the middle, so together they make a V.

import AppKit

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
// No alpha channel: App Store Connect rejects icons that have one.
let context = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!

let colors = [CGColor(red: 0.07, green: 0.09, blue: 0.24, alpha: 1), CGColor(red: 0.42, green: 0.16, blue: 0.62, alpha: 1),
              CGColor(red: 0.95, green: 0.38, blue: 0.45, alpha: 1)]
let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 0.6, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size), end: CGPoint(x: size, y: 0), options: [])

let heights: [CGFloat] = [560, 470, 370, 270, 180, 270, 370, 470, 560]
let bar: CGFloat = 66, gap: CGFloat = 26
let total = CGFloat(heights.count) * bar + CGFloat(heights.count - 1) * gap
let base: CGFloat = 232  // CoreGraphics is y-up: bars stand on this line
for (i, h) in heights.enumerated() {
    let x = (CGFloat(size) - total) / 2 + CGFloat(i) * (bar + gap)
    let rect = CGRect(x: x, y: base, width: bar, height: h)
    let alpha = 0.55 + 0.45 * abs(CGFloat(i) - 4) / 4
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: alpha))
    context.addPath(CGPath(roundedRect: rect, cornerWidth: bar / 2, cornerHeight: bar / 2, transform: nil))
    context.fillPath()
}

let image = context.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
