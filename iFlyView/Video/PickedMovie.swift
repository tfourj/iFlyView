import AVFoundation
import Photos
import PhotosUI
import SwiftUI

/// A copy of the chosen video, which replaces the one before.
struct PickedMovie: Transferable {
    let url: URL

    private static let folder = FileManager.default.temporaryDirectory.appending(path: "PickedMovie")

    static func remove() { try? FileManager.default.removeItem(at: folder) }

    /// The picker hands out slow motion videos slowed down, at 30 fps. With access to Photos those come at full speed.
    static func load(_ item: PhotosPickerItem) async -> PickedMovie? {
        if let id = item.itemIdentifier, let movie = await fullSpeed(id) { return movie }
        return try? await item.loadTransferable(type: PickedMovie.self)
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try PickedMovie(copying: $0.file) }
    }

    private init(copying file: URL) throws {
        Self.remove()
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        url = Self.folder.appending(path: file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: url)
    }

    /// The video as it was recorded, without edits. Nil if it has a usual frame rate or can't be read.
    static func fullSpeed(_ id: String) async -> PickedMovie? {
        let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard access == .authorized || access == .limited else { return nil }
        guard let video = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
            AppLog.write("No access to this video in Photos")
            return nil
        }
        let options = PHVideoRequestOptions()
        options.version = .original
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        let asset = await withCheckedContinuation { done in
            PHImageManager.default().requestAVAsset(forVideo: video, options: options) { asset, _, _ in
                done.resume(returning: asset as? AVURLAsset)
            }
        }
        guard let asset, let track = try? await asset.loadTracks(withMediaType: .video).first,
              let rate = try? await track.load(.nominalFrameRate), rate > 61 else { return nil }
        do { return try PickedMovie(copying: asset.url) } catch {
            AppLog.write("Can't copy the original video: \(error)")
            return nil
        }
    }
}
