import SwiftUI
import Combine
import Photos
import Vision
import UIKit

// MARK: - 相似照片组数据模型

struct SimilarPhotoCandidate: Identifiable, Hashable {
    let id: String
    let creationDate: Date?
    let pixelCount: Int
    let isFavorite: Bool
    let sharpnessScore: Double
}

struct SimilarPhotoCluster: Identifiable {
    let id = UUID()
    let items: [SimilarPhotoCandidate]

    var bestAssetID: String { items.first?.id ?? "" }
    var redundantIDs: [String] { Array(items.dropFirst().map(\.id)) }
}

// MARK: - 本地离线相似照片检索引擎（VNGenerateImageFeaturePrintRequest）

@MainActor
final class SimilarPhotoEngine: ObservableObject {

    @Published private(set) var isScanning = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var statusText = ""
    @Published private(set) var clusters: [SimilarPhotoCluster] = []
    @Published var selectedForDeletion: Set<String> = []
    @Published var sameDayOnly: Bool = true

    func scanSimilarPhotos() {
        guard !isScanning else { return }
        isScanning = true
        progress = 0
        clusters = []
        selectedForDeletion = []
        statusText = "正在读取近期照片..."

        let restrictSameDay = sameDayOnly

        Task {
            let found = await Task.detached(priority: .userInitiated) {
                Self.runFeaturePrintClustering(sameDayOnly: restrictSameDay) { pct, hint in
                    Task { @MainActor in
                        self.progress = pct
                        self.statusText = hint
                    }
                }
            }.value

            self.clusters = found
            self.selectedForDeletion = Set(found.flatMap(\.redundantIDs))
            self.statusText = found.isEmpty
                ? "未发现构图高度重复的相似照片"
                : "共发现 \(found.count) 组相似照片，已自动保留每组最佳画质"
            self.isScanning = false
            self.progress = 1.0
        }
    }

    func toggleSelection(_ assetID: String) {
        if selectedForDeletion.contains(assetID) {
            selectedForDeletion.remove(assetID)
        } else {
            selectedForDeletion.insert(assetID)
        }
    }

    func deleteSelected(using photoService: PhotoLibraryService) async throws -> Int {
        let idsToDelete = Array(selectedForDeletion)
        guard !idsToDelete.isEmpty else { return 0 }

        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: idsToDelete, options: nil)
        var assets: [PHAsset] = []
        fetchResult.enumerateObjects { asset, _, _ in
            assets.append(asset)
        }
        guard !assets.isEmpty else { return 0 }

        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets as NSFastEnumeration)
        }

        let deletedSet = Set(idsToDelete)
        self.clusters = self.clusters.compactMap { group in
            let remaining = group.items.filter { !deletedSet.contains($0.id) }
            return remaining.count >= 2 ? SimilarPhotoCluster(items: remaining) : nil
        }
        self.selectedForDeletion.removeAll()
        photoService.reloadAssets()
        return assets.count
    }

    // MARK: - 后台隔离特征向量提取与聚类

    private nonisolated static func runFeaturePrintClustering(
        sameDayOnly: Bool,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) -> [SimilarPhotoCluster] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 320
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)

        let fetchResult = PHAsset.fetchAssets(with: options)
        var assets: [PHAsset] = []
        fetchResult.enumerateObjects { asset, _, _ in
            if !asset.mediaSubtypes.contains(.photoScreenshot) {
                assets.append(asset)
            }
        }

        guard assets.count >= 2 else { return [] }

        struct ExtractedItem {
            let candidate: SimilarPhotoCandidate
            let featurePrint: VNFeaturePrintObservation
        }

        var extracted: [ExtractedItem] = []
        let total = assets.count

        for (idx, asset) in assets.enumerated() {
            if idx % 20 == 0 {
                let pct = Double(idx) / Double(total) * 0.75
                onProgress(pct, "正在提取视觉特征向量（\(idx)/\(total)）...")
            }

            autoreleasepool {
                guard let uiImage = fetchFastThumbnailSync(for: asset, size: CGSize(width: 256, height: 256)),
                      let cgImage = uiImage.cgImage,
                      let fp = computeFeaturePrint(cgImage: cgImage) else {
                    return
                }

                let sharp = estimateSharpness(cgImage: cgImage)
                let candidate = SimilarPhotoCandidate(
                    id: asset.localIdentifier,
                    creationDate: asset.creationDate,
                    pixelCount: asset.pixelWidth * asset.pixelHeight,
                    isFavorite: asset.isFavorite,
                    sharpnessScore: sharp
                )
                extracted.append(ExtractedItem(candidate: candidate, featurePrint: fp))
            }
        }

        onProgress(0.85, "正在比对相似度并评选最佳画质...")

        var visited = Array(repeating: false, count: extracted.count)
        var resultGroups: [SimilarPhotoCluster] = []
        let distanceThreshold: Float = {
            if #available(iOS 17.0, *) { return 9.2 }
            return 0.42
        }()

        for i in 0..<extracted.count {
            if visited[i] { continue }
            var groupMembers: [SimilarPhotoCandidate] = [extracted[i].candidate]
            visited[i] = true

            for j in (i + 1)..<extracted.count {
                if visited[j] { continue }

                if sameDayOnly,
                   let d1 = extracted[i].candidate.creationDate,
                   let d2 = extracted[j].candidate.creationDate,
                   abs(d1.timeIntervalSince(d2)) > 86_400 {
                    continue
                }

                var dist: Float = 999
                if (try? extracted[i].featurePrint.computeDistance(&dist, to: extracted[j].featurePrint)) != nil,
                   dist <= distanceThreshold {
                    visited[j] = true
                    groupMembers.append(extracted[j].candidate)
                }
            }

            if groupMembers.count >= 2 {
                // 自动将收藏、高分辨率、最清晰的一张排在首位作为「推荐保留」
                let sortedMembers = groupMembers.sorted { a, b in
                    if a.isFavorite != b.isFavorite { return a.isFavorite }
                    let scoreA = a.sharpnessScore * 0.7 + Double(min(a.pixelCount, 12_000_000)) / 12_000_000.0 * 0.3
                    let scoreB = b.sharpnessScore * 0.7 + Double(min(b.pixelCount, 12_000_000)) / 12_000_000.0 * 0.3
                    return scoreA > scoreB
                }
                resultGroups.append(SimilarPhotoCluster(items: sortedMembers))
            }
        }

        return resultGroups
    }

    private nonisolated static func computeFeaturePrint(cgImage: CGImage) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        if #available(iOS 17.0, *) {
            request.revision = VNGenerateImageFeaturePrintRequestRevision2
        }
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil else { return nil }
        return request.results?.first as? VNFeaturePrintObservation
    }

    private nonisolated static func estimateSharpness(cgImage: CGImage) -> Double {
        let w = 64, h = 64
        var pixels = [UInt8](repeating: 0, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return 0 }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        var edgeSum: Double = 0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let c = Int(pixels[y * w + x])
                let dx = abs(c - Int(pixels[y * w + (x + 1)]))
                let dy = abs(c - Int(pixels[(y + 1) * w + x]))
                edgeSum += Double(dx + dy)
            }
        }
        return edgeSum / Double((w - 2) * (h - 2) * 255)
    }

    private nonisolated static func fetchFastThumbnailSync(for asset: PHAsset, size: CGSize) -> UIImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .fastFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false

        var image: UIImage?
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: size,
            contentMode: .aspectFit,
            options: options
        ) { img, _ in
            image = img
        }
        return image
    }
}

// MARK: - 相似照片清理界面

struct SimilarPhotoFinderView: View {

    @ObservedObject var photoService: PhotoLibraryService
    @StateObject private var engine = SimilarPhotoEngine()
    @State private var alertMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            // 顶部控制栏
            VStack(alignment: .leading, spacing: 10) {
                Toggle("仅比对同一天内拍摄的连拍/重复构图（推荐）", isOn: $engine.sameDayOnly)
                    .font(.subheadline)
                    .onChange(of: engine.sameDayOnly) { _, _ in
                        engine.scanSimilarPhotos()
                    }

                if engine.isScanning {
                    ProgressView(value: engine.progress)
                }

                HStack {
                    Text(engine.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !engine.isScanning {
                        Button("重新扫描") {
                            engine.scanSimilarPhotos()
                        }
                        .font(.caption.weight(.medium))
                    }
                }
            }
            .padding()
            .background(Color(.secondarySystemBackground))

            // 相似组列表
            if engine.clusters.isEmpty && !engine.isScanning {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.green)
                    Text("相册很整洁，未发现重复废片")
                        .font(.headline)
                    Text("所有比对均在本地离线完成，不上传任何照片。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(Array(engine.clusters.enumerated()), id: \.element.id) { index, group in
                            clusterCard(index: index + 1, group: group)
                        }
                    }
                    .padding()
                }
            }

            // 底部一键清理栏
            if !engine.selectedForDeletion.isEmpty {
                VStack(spacing: 8) {
                    Button(role: .destructive) {
                        performCleanup()
                    } label: {
                        Label("清理选中的 \(engine.selectedForDeletion.count) 张相似照片", systemImage: "trash.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
                .padding()
                .background(.ultraThinMaterial)
            }
        }
        .navigationTitle("相似照片留优去重")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if engine.clusters.isEmpty {
                engine.scanSimilarPhotos()
            }
        }
        .alert("提示", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private func clusterCard(index: Int, group: SimilarPhotoCluster) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("相似组 #\(index)（共 \(group.items.count) 张）")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let date = group.items.first?.creationDate {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(group.items) { item in
                        let isBest = (item.id == group.bestAssetID)
                        let isMarkedDelete = engine.selectedForDeletion.contains(item.id)

                        ZStack(alignment: .topLeading) {
                            SimilarThumbCell(assetID: item.id, photoService: photoService)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(isBest ? Color.green : (isMarkedDelete ? Color.red : Color.clear), lineWidth: 2.5)
                                )

                            if isBest {
                                Text("最佳画质")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(Color.green, in: Capsule())
                                    .padding(6)
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: isMarkedDelete ? "trash.circle.fill" : "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(isMarkedDelete ? Color.red : Color.green)
                                .background(Color.white, in: Circle())
                                .padding(6)
                        }
                        .onTapGesture {
                            engine.toggleSelection(item.id)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func performCleanup() {
        Task {
            do {
                let count = try await engine.deleteSelected(using: photoService)
                alertMessage = "已将 \(count) 张重复照片移入系统「最近删除」，30 天内可随时恢复。"
            } catch {
                alertMessage = "清理未完成：\(error.localizedDescription)"
            }
        }
    }
}

private struct SimilarThumbCell: View {

    let assetID: String
    @ObservedObject var photoService: PhotoLibraryService

    @State private var image: UIImage?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.15))
            .frame(width: 112, height: 112)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    ProgressView()
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .onAppear {
                guard image == nil, let asset = photoService.asset(for: assetID) else { return }
                requestID = photoService.thumbnailLoader.requestThumbnail(
                    for: asset,
                    targetSize: CGSize(width: 280, height: 280)
                ) { fetched, _ in
                    if let fetched { self.image = fetched }
                }
            }
            .onDisappear {
                photoService.thumbnailLoader.cancelRequest(requestID)
                requestID = PHInvalidImageRequestID
            }
    }
}
