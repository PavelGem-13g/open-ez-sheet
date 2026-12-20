import Foundation
import ImageIO
import CoreGraphics
import EZSheetCore

final class DiagnosticBag {
    private(set) var items: [Diagnostic] = []
    private var seen = Set<String>()

    func add(_ code: String, severity: DiagnosticSeverity = .warning, message: String, location: String? = nil) {
        let diagnostic = Diagnostic(code: code, severity: severity, message: message, location: location, recoverable: true)
        if seen.insert(diagnostic.id).inserted {
            items.append(diagnostic)
        }
    }
}

struct ResolvedImage {
    let assetId: String
    let alt: String?
    let width: Int?
    let height: Int?
}

enum ImageResolution {
    case image(ResolvedImage)
    case unsupported(alt: String?, diagnosticId: String)
    case none
}

final class DocxMedia {
    private let archive: DocxArchive
    private let documentPart: String
    private let relationships: [String: Relationship]
    private let options: ParseOptions
    private let diagnostics: DiagnosticBag

    private(set) var assetsByID: [String: AssetMeta] = [:]
    private(set) var assetData: [String: Data] = [:]
    private var idBySHA: [String: String] = [:]
    private(set) var totalBytes = 0

    init(archive: DocxArchive, documentPart: String, relationships: [String: Relationship], options: ParseOptions, diagnostics: DiagnosticBag) {
        self.archive = archive
        self.documentPart = documentPart
        self.relationships = relationships
        self.options = options
        self.diagnostics = diagnostics
    }

    func resolve(relId: String, alt: String?, location: String? = nil) -> ImageResolution {
        guard let rel = relationships[relId], rel.type.hasSuffix("/image") else {
            diagnostics.add("image_corrupted", message: "Ссылка на изображение не найдена.", location: location)
            return .unsupported(alt: alt, diagnosticId: "image_corrupted")
        }
        if rel.isExternal {
            diagnostics.add("unsupported_object", message: "Внешнее изображение не загружается.", location: location)
            return .unsupported(alt: alt, diagnosticId: "unsupported_object")
        }
        guard let target = DocxArchive.resolveTarget(basePart: documentPart, target: rel.target),
              archive.contains(target) else {
            diagnostics.add("image_corrupted", message: "Файл изображения отсутствует в пакете DOCX.", location: location)
            return .unsupported(alt: alt, diagnosticId: "image_corrupted")
        }
        let entry: Data
        do {
            entry = try archive.data(for: target)
        } catch {
            diagnostics.add("image_corrupted", message: "Не удалось извлечь изображение \(target).", location: location)
            return .unsupported(alt: alt, diagnosticId: "image_corrupted")
        }
        if entry.count > options.maxImageBytes {
            diagnostics.add("image_too_large", message: "Изображение \(target) превышает лимит размера.", location: location)
            return .unsupported(alt: alt, diagnosticId: "image_too_large")
        }
        if totalBytes + entry.count > options.maxTotalImageBytes {
            diagnostics.add("image_too_large", message: "Суммарный размер изображений превышает лимит.", location: location)
            return .unsupported(alt: alt, diagnosticId: "image_too_large")
        }

        let ext = (target as NSString).pathExtension.lowercased()
        let mime: String
        switch ext {
        case "png": mime = "image/png"
        case "jpg", "jpeg": mime = "image/jpeg"
        case "heic", "heif": mime = "image/heic"
        case "gif": mime = "image/gif"
        case "bmp": mime = "image/bmp"
        case "tif", "tiff": mime = "image/tiff"
        default:
            diagnostics.add("unsupported_object", message: "Формат изображения .\(ext) не поддерживается.", location: location)
            return .unsupported(alt: alt, diagnosticId: "unsupported_object")
        }

        guard let source = CGImageSourceCreateWithData(entry as CFData, nil) else {
            diagnostics.add("image_corrupted", message: "Изображение \(target) повреждено.", location: location)
            return .unsupported(alt: alt, diagnosticId: "image_corrupted")
        }
        var width: Int?
        var height: Int?
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
            height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        }

        var outputData = entry
        var outputMime = mime
        var outputWidth = width
        var outputHeight = height

        if let w = width, let h = height, max(w, h) > options.maxImagePixels {
            let maxSide = options.maxImagePixels
            let scale = Double(maxSide) / Double(max(w, h))
            let targetW = max(1, Int((Double(w) * scale).rounded()))
            let targetH = max(1, Int((Double(h) * scale).rounded()))
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                diagnostics.add("image_corrupted", message: "Не удалось декодировать изображение \(target).", location: location)
                return .unsupported(alt: alt, diagnosticId: "image_corrupted")
            }
            let usePNG = ext == "png" || ext == "gif" || ext == "bmp"
            let uti = usePNG ? "public.png" : "public.jpeg"
            let mutable = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(mutable, uti as CFString, 1, nil) else {
                diagnostics.add("image_corrupted", message: "Не удалось перекодировать изображение \(target).", location: location)
                return .unsupported(alt: alt, diagnosticId: "image_corrupted")
            }
            let propsOut: [CFString: Any] = usePNG ? [:] : [kCGImageDestinationLossyCompressionQuality: 0.85]
            CGImageDestinationAddImage(dest, cgImage, propsOut as CFDictionary)
            guard CGImageDestinationFinalize(dest) else {
                diagnostics.add("image_corrupted", message: "Не удалось сохранить изображение \(target).", location: location)
                return .unsupported(alt: alt, diagnosticId: "image_corrupted")
            }
            outputData = mutable as Data
            outputMime = usePNG ? "image/png" : "image/jpeg"
            outputWidth = targetW
            outputHeight = targetH
        } else if width == nil || height == nil {
            if let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                outputWidth = cgImage.width
                outputHeight = cgImage.height
            } else {
                diagnostics.add("image_corrupted", message: "Изображение \(target) повреждено.", location: location)
                return .unsupported(alt: alt, diagnosticId: "image_corrupted")
            }
        }

        if outputData.count > options.maxImageBytes {
            diagnostics.add("image_too_large", message: "Изображение \(target) превышает лимит после обработки.", location: location)
            return .unsupported(alt: alt, diagnosticId: "image_too_large")
        }
        if totalBytes + outputData.count > options.maxTotalImageBytes {
            diagnostics.add("image_too_large", message: "Суммарный размер изображений превышает лимит.", location: location)
            return .unsupported(alt: alt, diagnosticId: "image_too_large")
        }

        let sha = outputData.sha256Hex
        if let existing = idBySHA[sha], let meta = assetsByID[existing] {
            return .image(ResolvedImage(assetId: meta.id, alt: alt, width: meta.width, height: meta.height))
        }
        let assetId = "img-" + String(sha.prefix(16))
        let meta = AssetMeta(
            id: assetId,
            sha256: sha,
            mime: outputMime,
            width: outputWidth,
            height: outputHeight,
            byteCount: outputData.count,
            fileName: (target as NSString).lastPathComponent
        )
        assetsByID[assetId] = meta
        assetData[assetId] = outputData
        idBySHA[sha] = assetId
        totalBytes += outputData.count
        return .image(ResolvedImage(assetId: assetId, alt: alt, width: outputWidth, height: outputHeight))
    }
}
