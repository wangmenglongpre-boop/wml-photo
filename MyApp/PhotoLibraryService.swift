import Foundation
import SwiftUI
import Combine
import Photos
import PhotosUI
import UIKit

// MARK: - 统一照片库服务（权限 + 仓储 + 变更监听，Phase 0.1 & 0.2）

@MainActor
final class PhotoLibraryService: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {

    // MARK: 对外暴露的响应式状态

    @Published private(set) var authStatus: PHAuthorizationStatus = .notDetermined
    @Published private(set) var photoCount: Int = 0
    @Published private(set) var videoCount: Int = 0
    @Published private(set) var recentPhotoIDs: [String] = []

    let thumbnailLoader = PhotoThumbnailLoader()
    let metadataIndex = PhotoMetadataIndex()
    let qualityAnalyzer = PhotoQualityAnalyzer()
    let arkService = ArkAIService()
    let aiMemory = PhotoAIMemoryStore()
    // MARK: 内部仓储与监听状态

    private var imageFetchResult: PHFetchResult<PHAsset>?
    private var videoFetchResult: PHFetchResult<PHAsset>?
    private var assetIndex: [String: PHAsset] = [:]
    private var isObservingChanges = false

    private let previewLimit = 30
    private let thumbnailTargetSize = CGSize(width: 360, height: 360)

    var hasPhotoAccess: Bool {
        authStatus == .authorized || authStatus == .limited
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }

    // MARK: 1. 权限管理 (PhotoAuthorization)

    func refreshAuthorizationStatus() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        authStatus = status

        if hasPhotoAccess {
            registerObserverIfNeeded()
            reloadAssets()
        } else {
            clearRepository()
        }
    }

    func requestAuthorization() {
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            self.authStatus = status
            if self.hasPhotoAccess {
                self.registerObserverIfNeeded()
                self.reloadAssets()
            }
        }
    }

    /// 在受限访问模式下，允许用户在 App 内直接增减授权照片（验证 Phase 0.2 & 0.4）
    func presentLimitedLibraryPicker() {
        guard authStatus == .limited,
              let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let rootVC = windowScene.windows.first(where: \.isKeyWindow)?.rootViewController else {
            return
        }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: rootVC)
    }

    func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: 2. 资源查询与索引 (PhotoAssetRepository)

    func reloadAssets() {
        guard hasPhotoAccess else {
            clearRepository()
            return
        }

        let imageOptions = PHFetchOptions()
        imageOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let fetchedImages = PHAsset.fetchAssets(with: .image, options: imageOptions)
        imageFetchResult = fetchedImages
        photoCount = fetchedImages.count

        let fetchedVideos = PHAsset.fetchAssets(with: .video, options: nil)
        videoFetchResult = fetchedVideos
        videoCount = fetchedVideos.count

        let count = min(fetchedImages.count, previewLimit)
        var ids: [String] = []
        var newIndex: [String: PHAsset] = [:]
        var assetsToCache: [PHAsset] = []

        ids.reserveCapacity(count)
        assetsToCache.reserveCapacity(count)

        for i in 0..<count {
            let asset = fetchedImages.object(at: i)
            ids.append(asset.localIdentifier)
            newIndex[asset.localIdentifier] = asset
            assetsToCache.append(asset)
        }

        assetIndex = newIndex
        recentPhotoIDs = ids
        thumbnailLoader.updateCache(for: assetsToCache, targetSize: thumbnailTargetSize)
        metadataIndex.rebuildIndex()
        aiMemory.pruneDeletedAssets()    }

    /// 统一通过 localIdentifier 获取底层 PHAsset（供展示层和后续 Vision/Agent 调用）
    func asset(for identifier: String) -> PHAsset? {
        if let cached = assetIndex[identifier] {
            return cached
        }
        return PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject
    }

    private func clearRepository() {
        imageFetchResult = nil
        videoFetchResult = nil
        assetIndex.removeAll()
        recentPhotoIDs = []
        photoCount = 0
        videoCount = 0
        thumbnailLoader.resetCache()
        metadataIndex.reset()
        qualityAnalyzer.reset()
    }

    // MARK: 3. 照片库变化监听 (PHPhotoLibraryChangeObserver)

    private func registerObserverIfNeeded() {
        guard !isObservingChanges else { return }
        PHPhotoLibrary.shared().register(self)
        isObservingChanges = true
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in
            self?.handleLibraryChange(changeInstance)
        }
    }

    private func handleLibraryChange(_ changeInstance: PHChange) {
        guard hasPhotoAccess else { return }

        let imagesChanged = imageFetchResult.flatMap { changeInstance.changeDetails(for: $0) } != nil
        let videosChanged = videoFetchResult.flatMap { changeInstance.changeDetails(for: $0) } != nil

        // 照片/视频发生增删，或 Limited Access 授权范围变化时自动刷新
        if imagesChanged || videosChanged || authStatus == .limited {
            reloadAssets()
        }
    }
}
