import AVFoundation
import ImageIO
import SaezuriCore
import UniformTypeIdentifiers

enum BookArtwork {
    /// Store a bounded thumbnail. The original audiobook remains at its URL.
    static func thumbnail(for asset: AVURLAsset, metadata: [AVMetadataItem]) async -> URL? {
        guard let version = try? MediaFileIdentity.version(asset.url),
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let folder = support.appendingPathComponent("moe.antimony.saezuri/Covers")
        let file = folder.appendingPathComponent(version + ".jpg")
        if FileManager.default.isReadableFile(atPath: file.path) { return file }
        var artwork = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork)
        if artwork.isEmpty {
            for format in (try? await asset.load(.availableMetadataFormats)) ?? [] {
                let items = (try? await asset.loadMetadata(for: format)) ?? []
                artwork += items.filter { [.iTunesMetadataCoverArt, .quickTimeMetadataArtwork, .id3MetadataAttachedPicture].contains($0.identifier) }
            }
        }
        for item in artwork {
            guard let data = try? await item.load(.dataValue),
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { continue }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                           kCGImageSourceCreateThumbnailWithTransform: true,
                                           kCGImageSourceThumbnailMaxPixelSize: 768]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { continue }
            let jpeg = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.87] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { continue }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try (jpeg as Data).write(to: file, options: .atomic)
                return file
            } catch { return nil }
        }
        return nil
    }
}
