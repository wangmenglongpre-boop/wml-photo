import Foundation
import SwiftUI
import Combine
import Photos
import Vision
import UIKit

// MARK: - Phase 1.1 分析结果模型

enum QualityCleanupTab: String, CaseIterable, Identifiable {
    case blurryOrDark = "模糊/废片"
    case similarBurst = "相似/连拍"
    case screenshots = "截图/隐私"

    var id: String { rawValue }
}

struct QualityIssueItem: Identifiable, Hashable, Sendable {
    let id: String              // PHAsset.localIdentifier
    let reason: String          // 诊断原因
    let sharpnessScore: Double  // 清晰度评分（越高越清晰）
    let isSensitive: Bool       // 是否包含身份证/银行卡/密码等敏感隐私
    let creationDate: Date?
}

struct SimilarClusterGroup: Identifiable, Sendable {
    let id = UUID()
    let bestAssetID: String         // 清晰度最高，推荐保留
    let duplicateAssetIDs: [String] // 其余相似/连拍照片，默认建议清理
    let bestSharpness: Double
}

private struct BatchAnalysisOutput: Sendable {
    let issues: [QualityIssueItem]
    let clusters: [SimilarClusterGroup]
    let screenshots: [QualityIssueItem]
}

// MARK: - Vision 图片质量分析器（Phase 1.1）

@MainActor
final class PhotoQualityAnalyzer: ObservableObject {

    @Published private(set) var isAnalyzing = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var analyzedCount = 0
    @Published private(set) var totalTargetCount = 0

    @Published private(set) var issueItems: [QualityIssueItem] = []
    @Published private(set) var similarGroups: [SimilarClusterGroup] = []
    @Published private(set) var screenshotItems: [QualityIssueItem] = []

    /// 基于元数据索引执行本地 Vision 质量分析（默认分析最近 300 张）
    func analyze(using metadataIndex: PhotoMetadataIndex, limit: Int = 300) {
        guard !isAnalyzing else { return }

        // 按拍摄时间降序选取最近 N 张照片的 ID
        let sortedRecords = metadataIndex.recordsByID.values
            .sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        let targetRecords = Array(sortedRecords.prefix(limit))

        isAnalyzing = true
        progress = 0
        analyzedCount = 0
        totalTargetCount = targetRecords.count
        issueItems = []
        similarGroups = []
        screenshotItems = []

        guard !targetRecords.isEmpty else {
            isAnalyzing = false
            return
        }

        Task {
            let output = await Task.detached(priority: .userInitiated) {
                Self.runBatchAnalysis(records: targetRecords) { current, total in
                    Task { @MainActor in
                        self.analyzedCount = current
                        self.progress = Double(current) / Double(total)
                    }
                }
            }.value

            self.issueItems = output.issues
            self.similarGroups = output.clusters
            self.screenshotItems = output.screenshots
            self.isAnalyzing = false
        }
    }

    /// 安全删除选中照片（系统弹出二次确认，移入相册“最近删除”保留 30 天）
    func deleteAssets(withIdentifiers ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var assetsToDelete: [PHAsset] = []
        fetchResult.enumerateObjects { asset, _, _ in
            assetsToDelete.append(asset)
        }
        guard !assetsToDelete.isEmpty else { return }

        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assetsToDelete as NSFastEnumeration)
        }

        let deletedSet = Set(ids)
        issueItems.removeAll { deletedSet.contains($0.id) }
        screenshotItems.removeAll { deletedSet.contains($0.id) }
        similarGroups = similarGroups.compactMap { group in
            let remainingDups = group.duplicateAssetIDs.filter { !deletedSet.contains($0) }
            if deletedSet.contains(group.bestAssetID) || remainingDups.isEmpty {
                return nil
            }
            return SimilarClusterGroup(
                bestAssetID: group.bestAssetID,
                duplicateAssetIDs: remainingDups,
                bestSharpness: group.bestSharpness
            )
        }
    }

    func reset() {
        isAnalyzing = false
        progress = 0
        analyzedCount = 0
        totalTargetCount = 0
        issueItems = []
        similarGroups = []
        screenshotItems = []
    }

    // MARK: - 后台隔离计算管线（不持有 UI 引用）

    private nonisolated static func runBatchAnalysis(
        records: [PhotoMetadataRecord],
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) -> BatchAnalysisOutput {
        var foundIssues: [QualityIssueItem] = []
        var foundScreenshots: [QualityIssueItem] = []

        struct FeatureSample {
            let assetID: String
            let date: Date
            let burstID: String?
            let sharpness: Double
            let featurePrint: VNFeaturePrintObservation
        }
        var samples: [FeatureSample] = []

        let total = records.count
        let ids = records.map(\.id)
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var assetMap: [String: PHAsset] = [:]
        assetMap.reserveCapacity(fetchResult.count)
        fetchResult.enumerateObjects { asset, _, _ in
            assetMap[asset.localIdentifier] = asset
        }

        for (index, record) in records.enumerated() {
            autoreleasepool {
                // 跳过用户手动收藏的重要照片
                if record.isFavorite { return }
                guard let asset = assetMap[record.id],
                      let uiImage = fetchLocalThumbnailSync(for: asset, size: CGSize(width: 256, height: 256)),
                      let cgImage = uiImage.cgImage else {
                    return
                }

                let (sharpness, brightness) = computeSharpnessAndBrightness(cgImage)

                if record.isScreenshot {
                    let ocr = detectSensitiveText(in: cgImage)
                    foundScreenshots.append(
                        QualityIssueItem(
                            id: record.id,
                            reason: ocr.summary,
                            sharpnessScore: sharpness,
                            isSensitive: ocr.isSensitive,
                            creationDate: record.creationDate
                        )
                    )
                } else {
                    // 1. 废片质量判定（黑屏/过曝/虚焦）
                    if brightness < 24 {
                        foundIssues.append(
                            QualityIssueItem(
                                id: record.id,
                                reason: "画面过暗（疑似误触黑屏）",
                                sharpnessScore: sharpness,
                                isSensitive: false,
                                creationDate: record.creationDate
                            )
                        )
                    } else if brightness > 242 {
                        foundIssues.append(
                            QualityIssueItem(
                                id: record.id,
                                reason: "严重过曝 / 纯白画面",
                                sharpnessScore: sharpness,
                                isSensitive: false,
                                creationDate: record.creationDate
                            )
                        )
                    } else if sharpness < 110 {
                        foundIssues.append(
                            QualityIssueItem(
                                id: record.id,
                                reason: String(format: "画面虚焦模糊（清晰度 %.0f）", sharpness),
                                sharpnessScore: sharpness,
                                isSensitive: false,
                                creationDate: record.creationDate
                            )
                        )
                    }

                    // 2. 提取 Vision 视觉特征指纹用于相似/连拍聚类
                    if let date = record.creationDate,
                       let fp = extractFeaturePrint(from: cgImage) {
                        samples.append(
                            FeatureSample(
                                assetID: record.id,
                                date: date,
                                burstID: record.burstIdentifier,
                                sharpness: sharpness,
                                featurePrint: fp
                            )
                        )
                    }
                }
            }

            if index % 10 == 0 || index == total - 1 {
                onProgress(index + 1, total)
            }
        }

        // 3. 连拍标识 + 60 秒时间窗口 + Vision 特征距离聚类
        var groups: [SimilarClusterGroup] = []
        var visited = Set<Int>()

        for i in 0..<samples.count {
            if visited.contains(i) { continue }
            var cluster = [samples[i]]
            visited.insert(i)

            for j in (i + 1)..<samples.count {
                if visited.contains(j) { continue }

                let sameBurst = (samples[i].burstID != nil && samples[i].burstID == samples[j].burstID)
                let timeDiff = abs(samples[i].date.timeIntervalSince(samples[j].date))

                if !sameBurst && timeDiff > 60 {
                    break
                }

                if sameBurst {
                    cluster.append(samples[j])
                    visited.insert(j)
                } else {
                    var distance: Float = 999
                    if (try? samples[i].featurePrint.computeDistance(&distance, to: samples[j].featurePrint)) != nil {
                        let threshold: Float = samples[i].featurePrint.requestRevision >= 2 ? 0.58 : 13.5
                        if distance < threshold {
                            cluster.append(samples[j])
                            visited.insert(j)
                        }
                    }
                }
            }

            if cluster.count >= 2 {
                let sorted = cluster.sorted { $0.sharpness > $1.sharpness }
                groups.append(
                    SimilarClusterGroup(
                        bestAssetID: sorted[0].assetID,
                        duplicateAssetIDs: sorted.dropFirst().map(\.assetID),
                        bestSharpness: sorted[0].sharpness
                    )
                )
            }
        }

        return BatchAnalysisOutput(
            issues: foundIssues,
            clusters: groups,
            screenshots: foundScreenshots
        )
    }

    private nonisolated static func fetchLocalThumbnailSync(for asset: PHAsset, size: CGSize) -> UIImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .fastFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false

        var resultImage: UIImage?
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: size,
            contentMode: .aspectFit,
            options: options
        ) { image, _ in
            resultImage = image
        }
        return resultImage
    }

    private nonisolated static func computeSharpnessAndBrightness(_ cgImage: CGImage) -> (sharpness: Double, brightness: Double) {
        let width = 128
        let height = 128
        let colorSpace = CGColorSpaceCreateDeviceGray()
        var pixels = [UInt8](repeating: 0, count: width * height)

        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return (500, 128)
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var brightnessSum: Double = 0
        for p in pixels {
            brightnessSum += Double(p)
        }
        let avgBrightness = brightnessSum / Double(pixels.count)

        var lapValues: [Double] = []
        lapValues.reserveCapacity((width - 2) * (height - 2))
        var lapSum: Double = 0

        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let idx = y * width + x
                let center = Double(pixels[idx])
                let top = Double(pixels[(y - 1) * width + x])
                let bottom = Double(pixels[(y + 1) * width + x])
                let left = Double(pixels[y * width + (x - 1)])
                let right = Double(pixels[y * width + (x + 1)])
                let lap = 4.0 * center - top - bottom - left - right
                lapValues.append(lap)
                lapSum += lap
            }
        }

        let count = Double(lapValues.count)
        let mean = lapSum / count
        var varianceSum: Double = 0
        for v in lapValues {
            let diff = v - mean
            varianceSum += diff * diff
        }
        return (varianceSum / count, avgBrightness)
    }

    private nonisolated static func extractFeaturePrint(from cgImage: CGImage) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            return request.results?.first as? VNFeaturePrintObservation
        } catch {
            return nil
        }
    }

    private nonisolated static func detectSensitiveText(in cgImage: CGImage) -> (isSensitive: Bool, summary: String) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            guard let observations = request.results else { return (false, "普通屏幕截图") }
            let fullText = observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")

            let sensitiveKeywords = ["身份证", "公民身份号码", "银行卡", "信用卡", "密码", "Passport", "Password", "CVV", "私钥", "助记词"]
            for kw in sensitiveKeywords where fullText.localizedCaseInsensitiveContains(kw) {
                return (true, "含敏感隐私（\(kw)）")
            }

            let tempKeywords = ["验证码", "取件码", "取餐码", "核销码", "支付成功", "订单详情", "快递", "账单"]
            for kw in tempKeywords where fullText.localizedCaseInsensitiveContains(kw) {
                return (false, "临时凭证（\(kw)）")
            }

            return (false, "普通屏幕截图")
        } catch {
            return (false, "普通屏幕截图")
        }
    }
}
