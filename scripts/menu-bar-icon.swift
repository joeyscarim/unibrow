// Makes the Mac app's menu bar icon: a one-colour silhouette of Browski, the
// Cyclops, from the icon artwork without its eye. The head and hair are
// filled; the unibrow, the white of the eye and the pupil are cut out.
//
// Usage:
//   swift scripts/menu-bar-icon.swift \
//       unibrow/Resources/Assets.xcassets/Browski.imageset/browski.png \
//       unibrowMac/Resources/Assets.xcassets/MenuBarIcon.imageset
import AppKit
import CoreGraphics

let args = CommandLine.arguments
let source = URL(fileURLWithPath: args[1])
let outDir = URL(fileURLWithPath: args[2])
let src = CGImageSourceCreateWithURL(source as CFURL, nil)!
let image = CGImageSourceCreateImageAtIndex(src, 0, nil)!
let n = 1024
var rgba = [UInt8](repeating: 0, count: n * n * 4)
let ctx = CGContext(data: &rgba, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))

// Eye, in the icon's units (top-left origin): see BrowskiView.
let eye = (x: 512.0, y: 1110.0, r: 360.0)
let iris = (x: 512.0, y: 1032.0, r: 360.0 * 0.58)
let pupilR = iris.r * 0.55

var mask = [Double](repeating: 0, count: n * n)
for y in 0..<n {
    for x in 0..<n {
        let i = (y * n + x) * 4
        let r = Double(rgba[i]), g = Double(rgba[i + 1])
        var on = r > g + 8 // skin and browns; the background is green
        let fx = Double(x) + 0.5, fy = Double(y) + 0.5
        // The unibrow: browns inside its box are cut out.
        let inBrowBox = x >= 215 && x <= 808 && y >= 385 && y <= 672
        if on && inBrowBox && r < 0xC4 { on = false }
        // The eye: the white is cut out, the iris left, the pupil cut out.
        let de = hypot(fx - eye.x, fy - eye.y)
        let di = hypot(fx - iris.x, fy - iris.y)
        if de < eye.r {
            on = di < iris.r && di >= pupilR
        }
        mask[y * n + x] = on ? 1 : 0
    }
}

/// How much of the 18-point canvas the figure takes, so it sits the same
/// size as the other icons in the menu bar rather than filling its space.
let figurePoints = 15.0
let canvasPoints = 18.0

func write(scale pixelsPerPoint: Int, name: String) {
    let size = Int(canvasPoints) * pixelsPerPoint
    let figure = figurePoints * Double(pixelsPerPoint)
    let inset = (Double(size) - figure) / 2
    let sourcePerPixel = Double(n) / figure
    let samples = 8
    var out = [UInt8](repeating: 0, count: size * size * 4)
    for y in 0..<size {
        for x in 0..<size {
            var sum = 0.0
            for sy in 0..<samples {
                for sx in 0..<samples {
                    let px = (Double(x) + (Double(sx) + 0.5) / Double(samples) - inset) * sourcePerPixel
                    let py = (Double(y) + (Double(sy) + 0.5) / Double(samples) - inset) * sourcePerPixel
                    let ix = Int(px), iy = Int(py)
                    if px >= 0, py >= 0, ix < n, iy < n { sum += mask[iy * n + ix] }
                }
            }
            out[(y * size + x) * 4 + 3] = UInt8((sum / Double(samples * samples) * 255).rounded())
        }
    }
    let c = CGContext(data: &out, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let img = c.makeImage()!
    let dest = CGImageDestinationCreateWithURL(outDir.appendingPathComponent(name) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}
write(scale: 1, name: "menubar.png")
write(scale: 2, name: "menubar@2x.png")
write(scale: 3, name: "menubar@3x.png")
