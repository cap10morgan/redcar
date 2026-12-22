import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// An image chosen for an agent, made small enough to send.
struct PickedImage: Identifiable, Sendable {
    let id = UUID()
    let data: Data
    let preview: CGImage

    /// Claude scales anything larger down anyway.
    private static let maxPixels = 2000

    /// Nil if the data isn't an image.
    @concurrent
    static func make(from data: Data) async -> PickedImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = scaled(source, to: maxPixels), let preview = scaled(source, to: 240) else { return nil }
        let output = NSMutableData()
        // PNG keeps screenshots of text sharp; photos would be huge as PNG.
        let isPhoto = CGImageSourceGetType(source).flatMap { UTType($0 as String) }.map { $0 != .png && $0 != .tiff } ?? true
        let type: UTType = isPhoto ? .jpeg : .png
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return PickedImage(data: output as Data, preview: preview)
    }

    private static func scaled(_ source: CGImageSource, to pixels: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ] as CFDictionary)
    }

    /// Images on the clipboard, when there is no text to paste instead.
    @MainActor
    static func fromClipboard() -> [Data] {
        #if os(macOS)
        let board = NSPasteboard.general
        guard board.string(forType: .string) == nil || board.types?.contains(.fileURL) == true else { return [] }
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier]]) as? [URL] ?? []
        if !files.isEmpty { return files.compactMap { try? Data(contentsOf: $0) } }
        return [board.data(forType: .png) ?? board.data(forType: .tiff)].compactMap(\.self)
        #else
        return (UIPasteboard.general.images ?? []).compactMap { $0.pngData() }
        #endif
    }
}
