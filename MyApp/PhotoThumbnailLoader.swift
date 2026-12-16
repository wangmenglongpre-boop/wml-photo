import Foundation
import Photos
import UIKit

// MARK: - 缩略图加载与缓存管理器（Phase 0.3）

@MainActor
final class PhotoThumbnailLoader {

    private let cachingManager = PHCachingImageManager()
    private var cachedAssets: [PHAsset] = []

    /// 预热指定资源列表的缩略图缓存
    func updateCache(for assets: [PHAsset], targetSize: CGSize) {
        let oldSet = Set(cachedAssets.map(\.localIdentifier))
        let newSet = Set(assets.map(\.localIdentifier))

        let toStop = cachedAssets.filter { !newSet.contains($0.localIdentifier) }
        let toStart = assets.filter { !oldSet.contains($0.localIdentifier) }

        let options = makeRequestOptions()

        if !toStop.isEmpty {
            cachingManager.stopCachingImages(
                for: toStop,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: options
            )
        }

        if !toStart.isEmpty {
            cachingManager.startCachingImages(
                for: toStart,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: options
            )
        }

        cachedAssets = assets
    }

    /// 清空全部缩略图缓存
    func resetCache() {
        cachingManager.stopCachingImagesForAllAssets()
        cachedAssets.removeAll()
    }

    /// 请求单张缩略图，返回 PHImageRequestID 供视图消失时取消
    @discardableResult
    func requestThumbnail(
        for asset: PHAsset,
        targetSize: CGSize,
        completion: @escaping @MainActor (UIImage?, Bool) -> Void
    ) -> PHImageRequestID {
        let options = makeRequestOptions()

        return cachingManager.requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFill,
            options: options
        ) { image, info in
            let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
            guard !isCancelled else { return }

            let isInCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false

            Task { @MainActor in
                completion(image, isInCloud)
            }
        }
    }

    /// 取消正在进行的缩略图解码请求
    func cancelRequest(_ requestID: PHImageRequestID) {
        guard requestID != PHInvalidImageRequestID else { return }
        cachingManager.cancelImageRequest(requestID)
    }

    private func makeRequestOptions() -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.isSynchronous = false
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        // 显式禁止隐式下载 iCloud 原图，留待后续云端授权流程控制
        options.isNetworkAccessAllowed = false
        return options
    }
}
