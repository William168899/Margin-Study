import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

struct ImportedQuestionImage: Sendable {
    let text: String
    let jpeg: Data
}

enum QuestionImage {
    static let recognitionPreparation = Task.detached(priority: .utility) { () -> Void in
        guard let context = CGContext(data: nil, width: 240, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 80))
        let font = CTFontCreateWithName("Helvetica" as CFString, 32, nil)
        let sample = NSAttributedString(string: "1 + 1 = 2",
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        context.textPosition = CGPoint(x: 24, y: 28)
        CTLineDraw(CTLineCreateWithAttributedString(sample), context)
        if let image = context.makeImage() { _ = try? recognizeText(in: image) }
    }

    nonisolated static func read(at url: URL) async throws -> ImportedQuestionImage {
        try await readInBackground {
            let hasScopedAccess = url.startAccessingSecurityScopedResource()
            defer {
                if hasScopedAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            return try read(source: CGImageSourceCreateWithURL(url as CFURL, nil))
        }
    }

    nonisolated static func read(data: Data) async throws -> ImportedQuestionImage {
        try await readInBackground {
            try read(source: CGImageSourceCreateWithData(data as CFData, nil))
        }
    }

    private nonisolated static func readInBackground(
        _ operation: @escaping @Sendable () throws -> ImportedQuestionImage
    ) async throws -> ImportedQuestionImage {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let imported = try operation()
            try Task.checkCancellation()
            return imported
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private nonisolated static func read(source: CGImageSource?) throws -> ImportedQuestionImage {
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            throw RecognitionError.unreadableImage
        }

        return try read(crop: image)
    }

    nonisolated static func read(crop image: CGImage, recognizedText: String? = nil) throws -> ImportedQuestionImage {
        let text = try recognizedText ?? recognizeText(in: image)
        try Task.checkCancellation()
        let jpeg = try makeAttachment(from: image)
        return ImportedQuestionImage(text: text, jpeg: jpeg)
    }

    private nonisolated static func recognizeText(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeight = 0.008
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            throw RecognitionError.processingFailed
        }
        return (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func makeAttachment(from image: CGImage) throws -> Data {
        let scale = min(1, 2048.0 / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            throw RecognitionError.processingFailed
        }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        context.interpolationQuality = .high
        context.draw(image, in: bounds)

        let data = NSMutableData()
        guard let flattened = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(
                data, UTType.jpeg.identifier as CFString, 1, nil
              ) else {
            throw RecognitionError.processingFailed
        }
        CGImageDestinationAddImage(
            destination, flattened, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw RecognitionError.processingFailed
        }
        return data as Data
    }

    private enum RecognitionError: LocalizedError {
        case unreadableImage
        case processingFailed

        var errorDescription: String? {
            switch self {
            case .unreadableImage:
                "This image couldn’t be opened. Try a PNG or JPEG."
            case .processingFailed:
                "Image processing couldn’t finish. Try a smaller image."
            }
        }
    }
}
