import CoreTransferable
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Pictures for Claude: scaled down before they are kept or sent.
enum ComposerImage {
    /// Claude scales anything larger down to this itself.
    static let longestSide = 1_568
    static let unreadable = "That image couldn’t be read."

    /// Nil if the data isn't a picture.
    @concurrent static func prepare(_ data: Data) async -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        // Screenshots are sharper and smaller as PNG; photos as JPEG.
        let png = encode(image, as: .png)
        if let png, png.count < 700_000 { return png }
        return encode(image, as: .jpeg) ?? png
    }

    /// Files that are images, or else an image. Copied text can carry a picture of itself, so text wins.
    @MainActor static func onClipboard() -> [Data] {
        #if os(macOS)
        let board = NSPasteboard.general
        let files = board.readObjects(forClasses: [NSURL.self], options: imageFiles) as? [URL] ?? []
        if !files.isEmpty { return files.compactMap { try? Data(contentsOf: $0) } }
        guard board.string(forType: .string) == nil else { return [] }
        return (board.pasteboardItems ?? []).compactMap { item in
            item.types.first { UTType($0.rawValue)?.conforms(to: .image) == true }.flatMap(item.data)
        }
        #else
        return UIPasteboard.general.hasStrings ? [] : (UIPasteboard.general.images ?? []).compactMap { $0.pngData() }
        #endif
    }

    #if os(macOS)
    @MainActor static let imageFiles: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true,
        .urlReadingContentsConformToTypes: [UTType.image.identifier],
    ]
    #endif

    private static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// An image dragged in from another app or Finder.
struct DroppedImage: Transferable {
    var data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { DroppedImage(data: $0) }
    }
}

extension Image {
    init?(data: Data) {
        #if os(macOS)
        guard let image = NSImage(data: data) else { return nil }
        self.init(nsImage: image)
        #else
        guard let image = UIImage(data: data) else { return nil }
        self.init(uiImage: image)
        #endif
    }
}
