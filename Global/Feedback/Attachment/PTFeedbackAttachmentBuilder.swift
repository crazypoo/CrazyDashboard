//
//  PTFeedbackAttachmentBuilder.swift
//  CrazyDashboard
//
//  Re-rendering strips EXIF/GPS metadata before encryption.
//

import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
public enum PTFeedbackAttachmentBuilder {
    public nonisolated static let maximumScreenshotBytes = 2 * 1024 * 1024
    public nonisolated static let maximumDimension: CGFloat = 2048

    public static func sanitizedJPEG(
        from image: UIImage,
        quality: CGFloat = 0.82
    ) throws -> PTFeedbackAttachmentDraft {
        let size = scaledSize(for: image.size)
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            throw PTFeedbackError.storageFailure("Invalid screenshot dimensions")
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let rendered = renderer.image { _ in
            UIColor.black.setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        // Try the existing lower-quality budget before rejecting the screenshot.
        // The old failure path encoded again only to report a byte count.
        let primary = rendered.jpegData(compressionQuality: quality)
        let fallback = primary.map { $0.count <= maximumScreenshotBytes } == true
            ? nil : rendered.jpegData(compressionQuality: 0.65)
        guard let data = [primary, fallback].compactMap({ $0 }).first(where: { $0.count <= maximumScreenshotBytes }) else {
            throw PTFeedbackError.payloadTooLarge(fallback?.count ?? primary?.count ?? 0)
        }
        return .init(
            kind: .screenshot,
            mimeType: "image/jpeg",
            data: data
        )
    }

    // NSItemProvider owns the temporary source URL until its callback returns.
    // Decode only a bounded, orientation-correct bitmap, flatten alpha onto
    // black, and encode a new JPEG without copying source metadata.
    public nonisolated static func sanitizedJPEG(fromFile url: URL) throws -> PTFeedbackAttachmentDraft {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let fileSize = values.fileSize,
              fileSize > 0, fileSize <= 64 * 1024 * 1024 else {
            throw PTFeedbackError.storageFailure("Invalid or oversized screenshot source")
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(maximumDimension),
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary),
              thumbnail.width > 0, thumbnail.height > 0,
              thumbnail.width <= Int(maximumDimension), thumbnail.height <= Int(maximumDimension),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: thumbnail.width, height: thumbnail.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw PTFeedbackError.storageFailure("Invalid screenshot image")
        }
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(thumbnail.width), height: CGFloat(thumbnail.height))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(bounds)
        context.draw(thumbnail, in: bounds)
        guard let rendered = context.makeImage() else {
            throw PTFeedbackError.storageFailure("Cannot redraw screenshot")
        }
        var lastSize = 0
        for quality in [0.82, 0.65] {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output as CFMutableData,
                                                                     UTType.jpeg.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(destination, rendered, [
                kCGImageDestinationLossyCompressionQuality: quality
            ] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { continue }
            lastSize = output.length
            if lastSize <= maximumScreenshotBytes {
                return .init(kind: .screenshot, mimeType: "image/jpeg", data: output as Data)
            }
        }
        throw PTFeedbackError.payloadTooLarge(lastSize)
    }

    public static func diagnosticsJSON(
        _ snapshot: PTFeedbackDiagnosticsSnapshot
    ) throws -> PTFeedbackAttachmentDraft {
        let payload: [String: Any] = [
            "schemaVersion": 1,
            "summary": snapshot.values
        ]
        let data = try JSONSerialization.data(
            withJSONObject: payload,
            options: [.sortedKeys]
        )
        guard data.count <= 512 * 1024 else {
            throw PTFeedbackError.payloadTooLarge(data.count)
        }
        return .init(
            kind: .diagnostics,
            mimeType: "application/json",
            data: data
        )
    }

    private static func scaledSize(for size: CGSize) -> CGSize {
        guard max(size.width, size.height) > maximumDimension else { return size }
        let scale = maximumDimension / max(size.width, size.height)
        return CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
    }
}
