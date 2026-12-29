//
// Net Report - a macOS application for running a local amateur radio net.
// Copyright (C) 2026  kidvelvet (W7SKW)
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.
//
// Draws Resources/AppIcon.icns: an antenna sending above a check-in list.
//
//   swift scripts/make-icon.swift
//
// Only needed when the artwork changes; the .icns is committed, and
// build-app.sh copies it into the app. The artwork is original on purpose: SF
// Symbols, which the app uses inside its windows, may not be used in app icons.
import AppKit
import SwiftUI

let blue = NSColor(srgbRed: 0.05, green: 0.27, blue: 0.62, alpha: 1)
let pale = NSColor(srgbRed: 0.62, green: 0.73, blue: 0.88, alpha: 1)

/// One drawing of the artwork. Fine detail only blurs at small sizes, so those
/// get bolder shapes, placed to land on whole pixels.
struct Artwork {
    var tip: CGFloat                 // height of the antenna's tip
    var tipRadius: CGFloat
    var stroke: CGFloat              // mast and waves
    var waves: [CGFloat]             // radii
    var spread: CGFloat              // how far each wave reaches, in degrees either side
    var page: CGRect
    var rows: [CGFloat]              // heights of the lines on the page
    var ticks: Bool

    static func forPixels(_ pixels: Int) -> Artwork {
        switch pixels {
        case ..<32: return .init(tip: 736, tipRadius: 64, stroke: 64, waves: [224], spread: 32,
                                 page: CGRect(x: 320, y: 192, width: 384, height: 320), rows: [416, 288], ticks: false)
        case ..<64: return .init(tip: 720, tipRadius: 64, stroke: 64, waves: [208], spread: 40,
                                 page: CGRect(x: 320, y: 160, width: 384, height: 320), rows: [384, 256], ticks: false)
        default:    return .init(tip: 684, tipRadius: 52, stroke: 40, waves: [132, 222], spread: 40,
                                 page: CGRect(x: 300, y: 168, width: 424, height: 300), rows: [398, 318, 238], ticks: true)
        }
    }
}

/// Everything is laid out on Apple's 1024-point icon grid, y up.
func draw(in ctx: CGContext, pixels: Int) {
    let art = Artwork.forPixels(pixels)
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    // The standard macOS tile: 824 points square, continuous corners.
    let tile = RoundedRectangle(cornerRadius: 185, style: .continuous)
        .path(in: CGRect(x: 100, y: 100, width: 824, height: 824)).cgPath
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -CGFloat(pixels) / 100), blur: CGFloat(pixels) / 50,
                  color: NSColor.black.withAlphaComponent(0.3).cgColor)
    ctx.addPath(tile); ctx.setFillColor(blue.cgColor); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    let sky = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                         colors: [NSColor(srgbRed: 0.24, green: 0.62, blue: 1, alpha: 1).cgColor, blue.cgColor] as CFArray,
                         locations: [0, 1])!
    ctx.drawLinearGradient(sky, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // Antenna: mast, tip, and waves out to both sides.
    let tip = CGPoint(x: 512, y: art.tip)
    ctx.setStrokeColor(.white); ctx.setFillColor(.white)
    ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.setLineWidth(art.stroke)
    ctx.move(to: tip); ctx.addLine(to: CGPoint(x: 512, y: art.page.midY)); ctx.strokePath()
    ctx.fillEllipse(in: CGRect(x: tip.x, y: tip.y, width: 0, height: 0).insetBy(dx: -art.tipRadius, dy: -art.tipRadius))
    let reach = art.spread * .pi / 180
    for radius in art.waves {
        for side: CGFloat in [0, .pi] {
            ctx.addArc(center: tip, radius: radius, startAngle: side - reach, endAngle: side + reach, clockwise: false)
            ctx.strokePath()
        }
    }

    // The check-in list: one tick and one line per station.
    ctx.addPath(CGPath(roundedRect: art.page, cornerWidth: 44, cornerHeight: 44, transform: nil)); ctx.fillPath()
    for (i, y) in art.rows.enumerated() {
        if art.ticks {
            ctx.setLineWidth(28)
            ctx.setStrokeColor(blue.cgColor)
            ctx.addLines(between: [CGPoint(x: 350, y: y), CGPoint(x: 371, y: y - 21), CGPoint(x: 409, y: y + 22)])
            ctx.strokePath()
            ctx.setStrokeColor(pale.cgColor)
            ctx.move(to: CGPoint(x: 470, y: y)); ctx.addLine(to: CGPoint(x: [668, 626, 650][i], y: y))
            ctx.strokePath()
        } else {
            ctx.setFillColor(blue.cgColor)
            ctx.fill(CGRect(x: art.page.minX + 64, y: y - 32, width: art.page.width - 128, height: 64))
        }
    }
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(in: ctx, pixels: pixels)
        let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
        try png.write(to: iconset.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
    }
}

let icns = root.appendingPathComponent("Resources/AppIcon.icns")
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
try tool.run(); tool.waitUntilExit()
guard tool.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Wrote \(icns.path)")
