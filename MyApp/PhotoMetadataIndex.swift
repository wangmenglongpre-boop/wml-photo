import Foundation
import Photos
import CoreLocation
import Foundation
import Combine
import Photos
import CoreLocation
// MARK: - 单张照片元数据记录（纯值类型，零图片解码）

struct PhotoMetadataRecord: Identifiable, Sendable {
    let id: String                  // PHAsset.localIdentifier
    let creationDate: Date?
    let pixelWidth: Int
    let pixelHeight: Int
    let isScreenshot: Bool
    let isLivePhoto: Bool
    let isFavorite: Bool
    let burstIdentifier: String?
    let representsBurst: Bool
    let latitude: Double?
    let longitude: Double?

    /// 像素总量（百万像素 MP）
    var megapixels: Double {
        Double(pixelWidth * pixelHeight) / 1_000_000.0
    }

    /// 长边小于 800px，通常为微信保存的小图或表情包
    var isLowResolution: Bool {
        max(pixelWidth, pixelHeight) > 0 && max(pixelWidth, pixelHeight) < 800
    }

    var hasLocation: Bool {
        latitude != nil && longitude != nil
    }
}

// MARK: - 本地照片元数据索引器（Phase 1.0）

@MainActor
final class PhotoMetadataIndex: ObservableObject {

    @Published private(set) var isIndexing = false
    @Published private(set) var lastBuildDurationMs: Int = 0

    /// 核心索引表：统一通过 localIdentifier 查询
    @Published private(set) var recordsByID: [String: PhotoMetadataRecord] = [:]

    /// 预分类 ID 列表（供 Phase 1.1 针对性调度 Vision 与 UI 展示）
    @Published private(set) var screenshotIDs: [String] = []
    @Published private(set) var burstKeyIDs: [String] = []
    @Published private(set) var lowResIDs: [String] = []
    @Published private(set) var favoriteIDs: [String] = []
    @Published private(set) var geotaggedIDs: [String] = []

    /// 扫描当前授权范围内的全部照片元数据（自动遵守 Limited Access 边界）
    func rebuildIndex() {
        guard !isIndexing else { return }
        isIndexing = true

        Task {
            let startTime = CFAbsoluteTimeGetCurrent()

            let snapshot = await Task.detached(priority: .userInitiated) {
                let options = PHFetchOptions()
                options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
                let fetchResult = PHAsset.fetchAssets(with: .image, options: options)

                var records: [String: PhotoMetadataRecord] = [:]
                records.reserveCapacity(fetchResult.count)

                var screenshots: [String] = []
                var bursts: [String] = []
                var lowRes: [String] = []
                var favorites: [String] = []
                var geotagged: [String] = []

                fetchResult.enumerateObjects { asset, _, _ in
                    let id = asset.localIdentifier
                    let isScreen = asset.mediaSubtypes.contains(.photoScreenshot)
                    let isLive = asset.mediaSubtypes.contains(.photoLive)
                    let coord = asset.location?.coordinate

                    let record = PhotoMetadataRecord(
                        id: id,
                        creationDate: asset.creationDate,
                        pixelWidth: asset.pixelWidth,
                        pixelHeight: asset.pixelHeight,
                        isScreenshot: isScreen,
                        isLivePhoto: isLive,
                        isFavorite: asset.isFavorite,
                        burstIdentifier: asset.burstIdentifier,
                        representsBurst: asset.representsBurst,
                        latitude: coord?.latitude,
                        longitude: coord?.longitude
                    )

                    records[id] = record

                    if isScreen { screenshots.append(id) }
                    if record.representsBurst || record.burstIdentifier != nil { bursts.append(id) }
                    if record.isLowResolution && !isScreen { lowRes.append(id) }
                    if record.isFavorite { favorites.append(id) }
                    if record.hasLocation { geotagged.append(id) }
                }

                return (records, screenshots, bursts, lowRes, favorites, geotagged)
            }.value

            self.recordsByID = snapshot.0
            self.screenshotIDs = snapshot.1
            self.burstKeyIDs = snapshot.2
            self.lowResIDs = snapshot.3
            self.favoriteIDs = snapshot.4
            self.geotaggedIDs = snapshot.5
            self.lastBuildDurationMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)
            self.isIndexing = false
        }
    }

    func reset() {
        recordsByID.removeAll()
        screenshotIDs.removeAll()
        burstKeyIDs.removeAll()
        lowResIDs.removeAll()
        favoriteIDs.removeAll()
        geotaggedIDs.removeAll()
        lastBuildDurationMs = 0
    }

    func record(for identifier: String) -> PhotoMetadataRecord? {
        recordsByID[identifier]
    }
}
