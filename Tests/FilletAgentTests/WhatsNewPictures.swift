import CoreGraphics
import CoreText
import FilletCore
import FilletViewport
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import simd

@testable import FilletAgent

/// Makes the pictures of the What's New notice (`WhatsNewItem.all`): a part, see-through around it,
/// for the notice's engineering paper. Runs when asked:
///
///     FILLET_WHATS_NEW_PICTURES=build/whats-new swift test --filter WhatsNewPictures
///
/// It writes `<picture>-light.png` and `<picture>-dark.png`, at twice the size of the notice's
/// picture. Look at them, then copy them into `App/Resources/Assets.xcassets/WhatsNew/<picture>.imageset`.
@Suite("Pictures for What's New", .enabled(if: ProcessInfo.processInfo.environment["FILLET_WHATS_NEW_PICTURES"] != nil))
@MainActor
struct WhatsNewPictures {
    private let size = CGSize(width: 1040, height: 560)
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../..").standardized

    @Test func supports() async throws {
        let scene = try await scene("App/Resources/Examples/Wall hook with fins.fillet")
        try write("supports") { dark in
            try part(scene, yaw: 52, pitch: 13, zoom: 1.34, isDark: dark, shift: -0.02)
        }
    }

    @Test func braces() async throws {
        let scene = try await scene("App/Resources/Examples/Castle gate with braces.fillet")
        try write("braces") { dark in
            try part(scene, yaw: 50, pitch: 14, zoom: 1.1, isDark: dark)
        }
    }

    /// `Benchmarks/supports/hook.js` without its fins, next to the commands that make it. First:
    /// `fillet run Benchmarks/supports/hook.js -o build/whats-new/hook.fillet`.
    @Test func filletCommand() async throws {
        let scene = try await scene("build/whats-new/hook.fillet")
        try write("fillet-command") { dark in
            let part = try part(scene, yaw: 48, pitch: 14, zoom: 1.14, isDark: dark, shift: 0.29)
            return try drawing { context in
                context.draw(part, in: CGRect(origin: .zero, size: size))
                terminal(["$ fillet setup", "$ fillet run hook.js \\", "    -o hook.fillet"],
                         in: CGRect(x: 52, y: 134, width: 560, height: 292), context, isDark: dark)
            }
        }
    }

    // MARK: Drawing

    private func scene(_ path: String) async throws -> ViewportScene {
        let document = try Document(data: Data(contentsOf: root.appending(path: path)))
        let model = await ModelEvaluator().evaluate(document)
        var options = DesignRendering.Options()
        options.presentation = true
        return DesignRendering.scene(document: document, model: model, options: options)
    }

    /// The part alone: rendered on white and on black, which between them say how much of each pixel
    /// is the part (or its shadow) and how much the background. `shift` moves it sideways, as a
    /// share of the width.
    private func part(_ scene: ViewportScene, yaw: Double, pitch: Double, zoom: Double, isDark: Bool, shift: Double = 0) throws -> CGImage {
        var camera = Camera()
        camera.yaw = yaw * .pi / 180
        camera.pitch = pitch * .pi / 180
        camera.fit(bounds: try #require(scene.modelBounds), aspect: size.width / size.height)
        camera.distance /= zoom
        camera.pan(translation: CGSize(width: size.width * shift, height: 0), viewSize: size)
        func pixels(_ background: UInt32) throws -> [UInt8] {
            var palette = DesignRendering.presentationPalette
            palette.backgroundTop = ViewportColor(hex: background)
            palette.backgroundBottom = ViewportColor(hex: background)
            palette.shadow = ViewportColor(hex: isDark ? 0x05080F : 0x1D2B45, alpha: isDark ? 0.6 : 0.34)
            palette.skyLight = ViewportPalette.light.skyLight
            palette.groundLight = ViewportPalette.light.groundLight
            // Twice as large, for smooth edges once it's drawn at `size`.
            let png = try DesignRendering.png(scene: scene, camera: camera, size: CGSize(width: size.width * 2, height: size.height * 2),
                                              palette: palette)
            let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
            return bytes(of: try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)))
        }
        let white = try pixels(0xFFFFFF), black = try pixels(0x000000)
        var out = [UInt8](repeating: 0, count: white.count)
        for i in stride(from: 0, to: out.count, by: 4) {
            let see = (0..<3).map { Int(white[i + $0]) - Int(black[i + $0]) }.max()!
            out[i + 3] = UInt8(clamping: 255 - see)
            for c in 0..<3 { out[i + c] = min(black[i + c], out[i + 3]) }  // premultiplied
        }
        return try #require(out.withUnsafeMutableBytes { context(on: $0.baseAddress)?.makeImage() })
    }

    /// A small terminal window.
    private func terminal(_ lines: [String], in frame: CGRect, _ context: CGContext, isDark: Bool) {
        func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
            CGColor(srgbRed: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, alpha: alpha)
        }
        let window = CGPath(roundedRect: frame, cornerWidth: 22, cornerHeight: 22, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -10), blur: 34, color: color(0x05080F, isDark ? 0.55 : 0.28))
        context.addPath(window)
        context.setFillColor(color(isDark ? 0x0B111E : 0x1D2B45))
        context.fillPath()
        context.restoreGState()
        context.addPath(window)
        context.setStrokeColor(color(0xFFFFFF, isDark ? 0.18 : 0.08))
        context.setLineWidth(2)
        context.strokePath()
        for i in 0..<3 {
            context.setFillColor(color(0xFFFFFF, 0.28))
            context.fillEllipse(in: CGRect(x: frame.minX + 28 + Double(i) * 30, y: frame.maxY - 46, width: 16, height: 16))
        }
        let font = CTFontCreateUIFontForLanguage(.userFixedPitch, 33, nil)!
        for (i, text) in lines.enumerated() {
            let line = NSMutableAttributedString()
            for character in text {
                line.append(NSAttributedString(string: String(character), attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(character == "$" ? 0xFF8A3D : 0xE4E9F2),
                ]))
            }
            context.textPosition = CGPoint(x: frame.minX + 30, y: frame.maxY - 116 - Double(i) * 60)
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }
    }

    // MARK: Images

    private func context(on data: UnsafeMutableRawPointer?) -> CGContext? {
        CGContext(data: data, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: Int(size.width) * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private func drawing(_ draw: (CGContext) throws -> Void) throws -> CGImage {
        let context = try #require(context(on: nil))
        try draw(context)
        return try #require(context.makeImage())
    }

    private func bytes(of image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: Int(size.width * size.height) * 4)
        bytes.withUnsafeMutableBytes {
            let context = context(on: $0.baseAddress)
            context?.interpolationQuality = .high
            context?.draw(image, in: CGRect(origin: .zero, size: size))
        }
        return bytes
    }

    private func write(_ name: String, _ make: (_ isDark: Bool) throws -> CGImage) throws {
        let folder = root.appending(path: ProcessInfo.processInfo.environment["FILLET_WHATS_NEW_PICTURES"]!)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for isDark in [false, true] {
            let file = folder.appending(path: "\(name)-\(isDark ? "dark" : "light").png")
            let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try make(isDark), nil)
            #expect(CGImageDestinationFinalize(destination))
        }
    }
}
