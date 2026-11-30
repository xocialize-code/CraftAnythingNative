// Makes Resources/AppIcon/AppIcon.icns from the artwork Gaea made (Resources/AppIcon/artwork.png):
// a square crop of the artwork, fitted to the macOS icon grid (an 824 px rounded square on a 1024 px canvas,
// with the grid's drop shadow), drawn at every size an .icns holds and packed with iconutil.
//
//   swift Tools/icon/make-icon.swift            (from the repository's root)
//
// The crop is fixed below, so the same artwork always gives the same icon. See Resources/AppIcon/README.md for
// where the artwork came from.
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let folder = root.appendingPathComponent("Resources/AppIcon")
let artwork = folder.appendingPathComponent("artwork.png")
/// The part of the 1024 px artwork that fills the icon: the window and the compass, centred, with the
/// artwork's own background around them.
let crop = CGRect(x: 160, y: 165, width: 700, height: 700)

func fail(_ why: String) -> Never {
    FileHandle.standardError.write(Data("make-icon: \(why)\n".utf8))
    exit(1)
}

guard let source = CGImageSourceCreateWithURL(artwork as CFURL, nil),
    let picture = CGImageSourceCreateImageAtIndex(source, 0, nil)
else { fail("can't read \(artwork.path)") }
guard picture.width == 1024, picture.height == 1024 else { fail("the artwork is \(picture.width)×\(picture.height), not 1024×1024") }
guard let cropped = picture.cropping(to: crop) else { fail("can't crop the artwork") }

/// The icon at `size` px: the body is 824/1024 of the canvas, centred, with corners of 185.4/1024 (Apple's grid).
func render(_ size: Int) -> CGImage {
    let s = CGFloat(size)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { fail("can't make a \(size) px canvas") }
    ctx.interpolationQuality = .high
    let body = CGRect(x: s * 100 / 1024, y: s * 100 / 1024, width: s * 824 / 1024, height: s * 824 / 1024)
    let radius = s * 185.4 / 1024
    let shape = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)
    // The grid's shadow: below the body, soft.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 10 / 1024), blur: s * 20 / 1024, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(CGColor(srgbRed: 0.07, green: 0.12, blue: 0.27, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()
    // The artwork, clipped to the body.
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    ctx.draw(cropped, in: body)
    ctx.restoreGState()
    // A hairline on the edge, so the body holds its shape on a dark Dock.
    ctx.addPath(shape)
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.12))
    ctx.setLineWidth(max(1, s / 512))
    ctx.strokePath()
    guard let image = ctx.makeImage() else { fail("can't finish the \(size) px icon") }
    return image
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { fail("can't write \(url.path)") }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fail("can't write \(url.path)") }
}

let fm = FileManager.default
let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try? fm.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: iconset) }
for points in [16, 32, 128, 256, 512] {
    writePNG(render(points), to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    writePNG(render(points * 2), to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
let preview = folder.appendingPathComponent("AppIcon-1024.png")
writePNG(render(1024), to: preview)

let icns = folder.appendingPathComponent("AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fail("iconutil failed (\(iconutil.terminationStatus))") }
print("Wrote \(icns.path) and \(preview.lastPathComponent)")
