import Foundation
import SwiftUI
import Combine
import Photos

// MARK: - 持久化存储的单条 AI 记忆模型

struct StoredMediaMemory: Codable, Identifiable, Sendable {
    var id: String { assetID }
    let assetID: String
    let isVideo: Bool
    let sceneTags: [String]
    let description: String
    let socialCaption: String
    let editSuggestion: String
    let modelUsed: String
    let savedAt: Date

    func toInsight() -> ArkMediaInsight {
        ArkMediaInsight(
            assetID: assetID,
            isVideo: isVideo,
            sceneTags: sceneTags,
            description: description,
            socialCaption: socialCaption,
            editSuggestion: editSuggestion,
            modelUsed: modelUsed,
            latencyMs: 0
        )
    }
}

// MARK: - 持久化存储的当日 AI 时光手账模型

struct SavedDailyMemory: Codable, Identifiable, Sendable {
    var id: String { dateKey }
    let dateKey: String
    let dateDisplay: String
    let title: String
    let story: String
    let tags: [String]
    let selectedAssetIDs: [String]
    let selectionReason: String
    let hasSavedPoster: Bool
    let hasSavedVideo: Bool
    let savedAt: Date
}

// MARK: - 本地 AI 记忆管理器（支持多词元智能拆词与加权检索）

@MainActor
final class PhotoAIMemoryStore: ObservableObject {

    @Published private(set) var memoriesByID: [String: StoredMediaMemory] = [:]
    @Published private(set) var dailyMemoriesByDate: [String: SavedDailyMemory] = [:]

    var totalSavedCount: Int { memoriesByID.count }

    var sortedMemories: [StoredMediaMemory] {
        memoriesByID.values.sorted { $0.savedAt > $1.savedAt }
    }

    var sortedDailyMemories: [SavedDailyMemory] {
        dailyMemoriesByDate.values.sorted { $0.dateKey > $1.dateKey }
    }

    var storageSizeText: String {
        var totalBytes: Int64 = 0
        for url in [fileURL, dailyFileURL] {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let bytes = attrs[.size] as? Int64 {
                totalBytes += bytes
            }
        }
        guard totalBytes > 0 else { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    private let fileURL: URL
    private let dailyFileURL: URL

    init() {
        let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        self.fileURL = supportDir.appendingPathComponent("wml_photo_ai_memory.json")
        self.dailyFileURL = supportDir.appendingPathComponent("wml_photo_daily_memories.json")
        loadFromDisk()
    }

    func insight(for assetID: String) -> ArkMediaInsight? {
        memoriesByID[assetID]?.toInsight()
    }

    func dailyMemory(for dateKey: String) -> SavedDailyMemory? {
        dailyMemoriesByDate[dateKey]
    }

    func save(insight: ArkMediaInsight) {
        let record = StoredMediaMemory(
            assetID: insight.assetID,
            isVideo: insight.isVideo,
            sceneTags: insight.sceneTags,
            description: insight.description,
            socialCaption: insight.socialCaption,
            editSuggestion: insight.editSuggestion,
            modelUsed: insight.modelUsed,
            savedAt: Date()
        )
        memoriesByID[insight.assetID] = record
        persistToDisk()
    }

    func saveDailyMemory(_ daily: SavedDailyMemory, modelUsed: String) {
        dailyMemoriesByDate[daily.dateKey] = daily

        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: daily.selectedAssetIDs, options: nil)
        var videoMap: [String: Bool] = [:]
        fetchResult.enumerateObjects { asset, _, _ in
            videoMap[asset.localIdentifier] = (asset.mediaType == .video)
        }

        for id in daily.selectedAssetIDs where memoriesByID[id] == nil {
            memoriesByID[id] = StoredMediaMemory(
                assetID: id,
                isVideo: videoMap[id] ?? false,
                sceneTags: daily.tags,
                description: "【\(daily.title)】\(daily.story)",
                socialCaption: daily.story,
                editSuggestion: "",
                modelUsed: modelUsed,
                savedAt: Date()
            )
        }

        persistToDisk()
    }

    func remove(assetID: String) {
        guard memoriesByID.removeValue(forKey: assetID) != nil else { return }
        persistToDisk()
    }

    func removeDailyMemory(dateKey: String) {
        guard dailyMemoriesByDate.removeValue(forKey: dateKey) != nil else { return }
        persistToDisk()
    }

    /// 结合口语停用词清洗 + 大模型提炼的中文词簇，在单图记忆与当日手账中按相关度加权检索
    func search(keyword: String, extraKeywords: [String] = []) -> [String] {
        let cleanedRaw = Self.stripFillerWords(from: keyword)
        let rawTokens = cleanedRaw
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .filter { !$0.isEmpty }

        var allTerms: [String] = []
        var seenTerms = Set<String>()
        for term in (extraKeywords + rawTokens + (cleanedRaw.isEmpty ? [] : [cleanedRaw])) {
            let t = term.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.count >= 1 && seenTerms.insert(t.lowercased()).inserted {
                allTerms.append(t)
            }
        }
        guard !allTerms.isEmpty else { return [] }

        var scoredAssets: [String: (score: Int, date: Date)] = [:]

        // 1. 单图/视频深度记忆加权匹配（标签命中 +3，描述命中 +2，配文命中 +1）
        for memory in memoriesByID.values {
            var score = 0
            let tagsJoined = memory.sceneTags.joined(separator: " ")
            for term in allTerms {
                if tagsJoined.localizedCaseInsensitiveContains(term) { score += 3 }
                if memory.description.localizedCaseInsensitiveContains(term) { score += 2 }
                if memory.socialCaption.localizedCaseInsensitiveContains(term) { score += 1 }
            }
            if score > 0 {
                scoredAssets[memory.assetID] = (score, memory.savedAt)
            }
        }

        // 2. 当日时光手账加权匹配
        for day in dailyMemoriesByDate.values {
            var score = 0
            let haystack = ([day.title, day.story, day.selectionReason] + day.tags).joined(separator: " ")
            for term in allTerms where haystack.localizedCaseInsensitiveContains(term) {
                score += 2
            }
            if score > 0 {
                for id in day.selectedAssetIDs {
                    let prev = scoredAssets[id]?.score ?? 0
                    scoredAssets[id] = (prev + score, day.savedAt)
                }
            }
        }

        return scoredAssets
            .sorted {
                if $0.value.score != $1.value.score { return $0.value.score > $1.value.score }
                return $0.value.date > $1.value.date
            }
            .map(\.key)
    }

    private static func stripFillerWords(from text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let fillers = ["帮我", "找一下", "找找", "寻找", "查看", "看看", "搜一下", "搜索", "拍的照片", "的照片", "的视频", "照片", "视频", "上次", "最近", "请问"]
        for word in fillers {
            result = result.replacingOccurrences(of: word, with: " ")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func pruneDeletedAssets() {
        let allIDs = Array(memoriesByID.keys)
        guard !allIDs.isEmpty else { return }

        Task {
            let validIDs: Set<String> = await Task.detached(priority: .utility) {
                let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: allIDs, options: nil)
                var existing = Set<String>()
                fetchResult.enumerateObjects { asset, _, _ in
                    existing.insert(asset.localIdentifier)
                }
                return existing
            }.value

            let beforeCount = memoriesByID.count
            memoriesByID = memoriesByID.filter { validIDs.contains($0.key) }
            if memoriesByID.count != beforeCount {
                persistToDisk()
            }
        }
    }

    func clearAll() {
        memoriesByID.removeAll()
        dailyMemoriesByDate.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
        try? FileManager.default.removeItem(at: dailyFileURL)
    }

    private func loadFromDisk() {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: StoredMediaMemory].self, from: data) {
            memoriesByID = decoded
        }
        if let dailyData = try? Data(contentsOf: dailyFileURL),
           let decodedDaily = try? JSONDecoder().decode([String: SavedDailyMemory].self, from: dailyData) {
            dailyMemoriesByDate = decodedDaily
        }
    }

    private func persistToDisk() {
        let snapshot = memoriesByID
        let dailySnapshot = dailyMemoriesByDate
        let targetURL = fileURL
        let targetDailyURL = dailyFileURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: targetURL, options: .atomic)
            }
            if let dailyData = try? JSONEncoder().encode(dailySnapshot) {
                try? dailyData.write(to: targetDailyURL, options: .atomic)
            }
        }
    }
}
