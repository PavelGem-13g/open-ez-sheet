import Foundation
import CoreGraphics
import ImageIO
import EZSheetCore
#if canImport(Vision)
import Vision
#endif

public struct OCRObservation: Sendable {
    public let text: String
    public let confidence: Float
    /// Normalized Vision coordinates (origin bottom-left).
    public let boundingBox: CGRect

    public init(text: String, confidence: Float, boundingBox: CGRect) {
        self.text = text
        self.confidence = confidence
        self.boundingBox = boundingBox
    }
}

public struct OCRPageResult: Sendable {
    public let text: String
    public let confidence: Float
    public let observations: [OCRObservation]

    public init(text: String, confidence: Float, observations: [OCRObservation] = []) {
        self.text = text
        self.confidence = confidence
        self.observations = observations
    }
}

public protocol OCREngine: Sendable {
    func recognize(image: CGImage, languages: [String]) async throws -> OCRPageResult
}

public struct VisionOCREngine: OCREngine {
    public init() {}

    public func recognize(image: CGImage, languages: [String]) async throws -> OCRPageResult {
        try Task.checkCancellation()
        #if canImport(Vision)
        return try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                var parsed: [OCRObservation] = []
                for observation in observations {
                    guard let candidate = observation.topCandidates(1).first else { continue }
                    let text = candidate.string.trimmed
                    if text.isEmpty { continue }
                    parsed.append(OCRObservation(
                        text: text,
                        confidence: candidate.confidence,
                        boundingBox: observation.boundingBox
                    ))
                }
                parsed.sort { a, b in
                    let ay = a.boundingBox.midY
                    let by = b.boundingBox.midY
                    if abs(ay - by) > 0.02 { return ay > by }
                    return a.boundingBox.minX < b.boundingBox.minX
                }
                let text = parsed.map(\.text).joined(separator: "\n")
                let avg = parsed.isEmpty ? 0 : parsed.reduce(Float(0)) { $0 + $1.confidence } / Float(parsed.count)
                continuation.resume(returning: OCRPageResult(text: text, confidence: avg, observations: parsed))
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = languages.isEmpty ? ["ru-RU", "en-US"] : languages
            request.automaticallyDetectsLanguage = languages.isEmpty
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([request])
            } catch {
                continuation.resume(throwing: error)
            }
        }
        #else
        throw ParserError.ocrUnavailable
        #endif
    }
}

enum OCRImageLoader {
    static func loadCGImage(url: URL, maxPixels: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ParserError.corruptedContainer
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let maxSide = max(width, height)
        if maxSide > maxPixels {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw ParserError.corruptedContainer
            }
            return image
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ParserError.corruptedContainer
        }
        // Account for EXIF orientation when available.
        if let orientation = props?[kCGImagePropertyOrientation] as? NSNumber, orientation.intValue != 1 {
            return applyOrientation(image, orientation: orientation.intValue)
        }
        return image
    }

    static func loadCGImage(data: Data, maxPixels: Int) throws -> CGImage {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ezsheet-img-\(UUID().uuidString)")
        do {
            try data.write(to: tmp, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tmp) }
            return try loadCGImage(url: tmp, maxPixels: maxPixels)
        }
    }

    private static func applyOrientation(_ image: CGImage, orientation: Int) -> CGImage {
        let width = image.width
        let height = image.height
        let swap = orientation >= 5 && orientation <= 8
        let targetW = swap ? height : width
        let targetH = swap ? width : height
        guard let ctx = CGContext(data: nil, width: targetW, height: targetH, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return image
        }
        ctx.translateBy(x: CGFloat(targetW) / 2, y: CGFloat(targetH) / 2)
        let angle: CGFloat
        switch orientation {
        case 3: angle = .pi
        case 6: angle = .pi / 2
        case 8: angle = -.pi / 2
        default: angle = 0
        }
        ctx.rotate(by: angle)
        if orientation == 2 || orientation == 4 || orientation == 5 || orientation == 7 {
            ctx.scaleBy(x: -1, y: 1)
        }
        ctx.draw(image, in: CGRect(x: -CGFloat(width) / 2, y: -CGFloat(height) / 2, width: CGFloat(width), height: CGFloat(height)))
        return ctx.makeImage() ?? image
    }
}

enum OCRTextPostProcessor {
    static func isUsable(text: String, averageConfidence: Float) -> Bool {
        let trimmed = text.trimmed
        guard !trimmed.isEmpty else { return false }
        let alnum = trimmed.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
        let nonSpace = trimmed.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
        guard nonSpace > 0 else { return false }
        if Double(alnum) / Double(nonSpace) < 0.2 { return false }
        if trimmed.count < 2 { return false }
        _ = averageConfidence
        return true
    }
}
