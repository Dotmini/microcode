import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

/// Renders pairing / invite QR codes.
///
/// Every QR in the app goes through one shared `CIContext`, created the first time a QR code is actually drawn.
/// It uses the default (Metal) renderer: the old per-call `.useSoftwareRenderer` contexts loaded the OpenGL software
/// renderer and the CoreImage filter plugins at launch and kept them resident while the app sat idle.
/// Results are cached by text, so re-rendering the same pairing URL is free.
enum QRCodeRenderer {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 16
        return cache
    }()

    /// - Parameters:
    ///   - text: The payload to encode. Empty text returns nil.
    ///   - correctionLevel: "L", "M", "Q" or "H".
    ///   - moduleScale: Output pixels per QR module (kept as integer scaling so modules stay sharp).
    static func image(for text: String, correctionLevel: String = "M", moduleScale: CGFloat = 10) -> NSImage? {
        guard !text.isEmpty else { return nil }
        let key = "\(correctionLevel)|\(moduleScale)|\(text)" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        guard let cgImage = cgImage(for: text, correctionLevel: correctionLevel, moduleScale: moduleScale) else {
            return nil
        }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.setObject(image, forKey: key)
        return image
    }

    /// The QR as a bitmap with `moduleScale` pixels per module (1 = one pixel per module), for callers that
    /// compose their own image (padding, logo, fixed pixel size).
    static func cgImage(for text: String, correctionLevel: String = "M", moduleScale: CGFloat = 1) -> CGImage? {
        guard !text.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = correctionLevel
        guard let output = filter.outputImage else { return nil }
        let scaled = moduleScale == 1
            ? output
            : output.transformed(by: CGAffineTransform(scaleX: moduleScale, y: moduleScale))
        return context.createCGImage(scaled, from: scaled.extent)
    }
}
