import Photos
import SwiftUI
import UIKit

/// A photo in the Apple TV's photo library (iCloud Photos).
struct PhotoItem: Identifiable, Hashable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
}

/// Reads the newest photos from the photo library and keeps the list up to date.
final class PhotoLibrary: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    enum Access { case unknown, allowed, denied }

    @Published private(set) var access: Access = .unknown
    @Published private(set) var photos: [PhotoItem] = []
    static let maxPhotos = 600

    let imageManager = PHCachingImageManager()

    func start() {
        PHPhotoLibrary.requestAuthorization { status in
            DispatchQueue.main.async {
                switch status {
                case .authorized, .limited:
                    self.access = .allowed
                    PHPhotoLibrary.shared().register(self)
                    self.reload()
                default:
                    self.access = .denied
                }
            }
        }
    }

    func reload() {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = Self.maxPhotos
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var items: [PhotoItem] = []
        items.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in items.append(PhotoItem(asset: asset)) }
        photos = items
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        DispatchQueue.main.async { self.reload() }
    }

    /// Loads a small picture for the grid.
    func thumbnail(for asset: PHAsset, size: CGSize, done: @escaping (UIImage?) -> Void) -> PHImageRequestID {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return imageManager.requestImage(
            for: asset, targetSize: size, contentMode: .aspectFill, options: options
        ) { image, _ in done(image) }
    }

    /// Loads the original photo file, downloading it from iCloud if needed.
    func originalData(
        for asset: PHAsset,
        progress: @escaping (Double) -> Void,
        done: @escaping (Data?, UInt32?) -> Void
    ) {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.version = .current
        options.isNetworkAccessAllowed = true
        options.progressHandler = { value, _, _, _ in
            DispatchQueue.main.async { progress(value) }
        }
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) {
            data, _, orientation, _ in
            done(data, orientation.rawValue)
        }
    }
}
