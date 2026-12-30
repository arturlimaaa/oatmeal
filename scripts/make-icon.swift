#!/usr/bin/env swift
// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
// Modified by Artur Lima for Oatmeal, 2026.

import AppKit
import Foundation

// Generates App/Resources/Oatmeal.icns: the OatmealBowl art on a cream squircle.
// Run from the repo root: swift scripts/make-icon.swift

let canvas: CGFloat = 1024
// macOS grid: the squircle fills 824 of 1024. macOS 26 boxes an icon that does
// not fill this shape in a grey plate.
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
let cream = NSColor(srgbRed: 249 / 255, green: 242 / 255, blue: 232 / 255, alpha: 1)

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let bowlURL = root.appendingPathComponent("App/Resources/Assets.xcassets/OatmealBowl.imageset/OatmealBowl@2x.png")
guard let bowl = NSImage(contentsOf: bowlURL) else { fatalError("missing \(bowlURL.path)") }

/// Apple-style squircle (superellipse) rather than a plain rounded rect.
func squircle(in rect: CGRect, n: CGFloat = 5) -> NSBezierPath {
    let path = NSBezierPath()
    let a = rect.width / 2, b = rect.height / 2
    let cx = rect.midX, cy = rect.midY
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let ct = cos(t), st = sin(t)
        let x = cx + a * CGFloat(sign(ct)) * pow(abs(ct), 2 / n)
        let y = cy + b * CGFloat(sign(st)) * pow(abs(st), 2 / n)
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.line(to: CGPoint(x: x, y: y)) }
    }
    path.close()
    return path
}

func sign(_ v: CGFloat) -> CGFloat { v < 0 ? -1 : 1 }

// An explicit pixel buffer, because NSImage.lockFocus renders at the screen's scale.
func png(pixels: Int) -> Data {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(pixels) / canvas, y: CGFloat(pixels) / canvas)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    // No baked drop shadow: macOS composites its own, and a painted one haloes on light backgrounds.
    squircle(in: plate).addClip()
    cream.setFill()
    plate.fill()
    // The art's own cream margin sets the padding: the bowl spans about two thirds of the plate.
    bowl.draw(in: plate)
    if pixels <= 16 {
        // At 16 px the art's thin rim averages into the cream, so redraw it one pixel wide.
        let rim = NSBezierPath(ovalIn: CGRect(x: 509 - 256, y: 514 - 256, width: 512, height: 512))
        rim.lineWidth = canvas / CGFloat(pixels)
        NSColor(srgbRed: 162 / 255, green: 104 / 255, blue: 46 / 255, alpha: 1).setStroke()
        rim.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let iconset = root.appendingPathComponent("build/Oatmeal.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for point in [16, 32, 128, 256, 512] {
    try! png(pixels: point).write(to: iconset.appendingPathComponent("icon_\(point)x\(point).png"))
    try! png(pixels: point * 2).write(to: iconset.appendingPathComponent("icon_\(point)x\(point)@2x.png"))
}

let out = root.appendingPathComponent("App/Resources/Oatmeal.icns")
let convert = Process()
convert.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
convert.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try! convert.run()
convert.waitUntilExit()
guard convert.terminationStatus == 0 else { fatalError("iconutil failed") }
print("wrote \(out.path)")
