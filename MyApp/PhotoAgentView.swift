import SwiftUI
import Combine
import Photos
import Vision
import UIKit

// MARK: - 结构化搜索意图模型（含中文记忆检索词与英文视觉特征词）

struct SearchQueryIntent: Sendable {
    let startDate: Date?
    let endDate: Date?
    let isScreenshot: Bool?
    let isFavorite: Bool?
    let hasLocation: Bool?
    let zhKeywords: [String]
    let visionTags: [String]
    let ocrKeywords: [String]
    let intentSummary: String
    let usedLLM: Bool
    let modelUsed: String
    let latencyMs: Int
}

private struct LocalVisionRecord: Codable, Sendable {
    let tags: [String]
    let ocrText: String
}

// MARK: - 本地全库视觉索引 + 自然语言检索引擎

@MainActor
final class LocalSmartSearchEngine: ObservableObject {

    @Published private(set) var isIndexing = false
    @Published private(set) var indexedCount = 0
    @Published private(set) var indexProgress: Double = 0

    @Published private(set) var isSearching = false
    @Published private(set) var searchStatusText = ""
    @Published private(set) var matchedIDs: [String] = []
    @Published private(set) var latestIntent: SearchQueryIntent?

    private var visionCache: [String: LocalVisionRecord] = [:]
    private let cacheFileURL: URL
    private let maxIndexLimit = 1000

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.cacheFileURL = dir.appendingPathComponent("wml_local_vision_index_v1.json")
        loadCacheFromDisk()
    }

    func buildIncrementalIndex(using metadataIndex: PhotoMetadataIndex) {
        guard !isIndexing else { return }

        let allRecords = Array(metadataIndex.recordsByID.values)
            .sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        let targetSlice = Array(allRecords.prefix(maxIndexLimit))

        let validSet = Set(allRecords.map(\.id))
        let beforePrune = visionCache.count
        visionCache = visionCache.filter { validSet.contains($0.key) }
        indexedCount = visionCache.count
        if visionCache.count != beforePrune {
            saveCacheToDisk()
        }

        let unindexed = targetSlice.filter { visionCache[$0.id] == nil }
        guard !unindexed.isEmpty else {
            indexProgress = 1.0
            return
        }

        isIndexing = true
        indexProgress = 0

        Task {
            let totalToIndex = unindexed.count
            let chunkSize = 40

            for offset in stride(from: 0, to: totalToIndex, by: chunkSize) {
                let end = min(offset + chunkSize, totalToIndex)
                let batch = Array(unindexed[offset..<end])

                let batchResult = await Task.detached(priority: .utility) {
                    Self.extractVisionBatch(records: batch)
                }.value

                for (id, rec) in batchResult {
                    self.visionCache[id] = rec
                }
                self.indexedCount = self.visionCache.count
                self.indexProgress = Double(end) / Double(totalToIndex)
                self.saveCacheToDisk()
            }

            self.isIndexing = false
        }
    }

    func search(
        query: String,
        using metadataIndex: PhotoMetadataIndex,
        arkService: ArkAIService
    ) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSearching else { return }

        isSearching = true
        matchedIDs = []
        latestIntent = nil
        searchStatusText = arkService.isVisionReady
            ? "正在用大模型解析搜索意图（仅发文本，不传照片）..."
            : "正在本地解析搜索条件..."

        let intent: SearchQueryIntent
        if arkService.isVisionReady,
           let llmIntent = try? await arkService.parseSearchIntent(query: trimmed) {
            intent = llmIntent
        } else {
            intent = Self.fallbackLocalIntent(for: trimmed)
        }
        self.latestIntent = intent

        var candidates = Array(metadataIndex.recordsByID.values)
            .sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }

        if let start = intent.startDate {
            candidates = candidates.filter { ($0.creationDate ?? .distantPast) >= start }
        }
        if let end = intent.endDate {
            candidates = candidates.filter { ($0.creationDate ?? .distantFuture) <= end }
        }
        if let needScreenshot = intent.isScreenshot {
            candidates = candidates.filter { $0.isScreenshot == needScreenshot }
        }
        if let needFav = intent.isFavorite {
            candidates = candidates.filter { $0.isFavorite == needFav }
        }
        if let needLoc = intent.hasLocation {
            candidates = candidates.filter { $0.hasLocation == needLoc }
        }

        if intent.visionTags.isEmpty && intent.ocrKeywords.isEmpty {
            let ids = Array(candidates.prefix(36).map(\.id))
            self.matchedIDs = ids
            self.searchStatusText = ids.isEmpty ? "未找到符合条件的照片" : "本地元数据匹配到 \(ids.count) 张照片"
            self.isSearching = false
            return
        }

        let searchPool = Array(candidates.prefix(maxIndexLimit))
        let missingRecords = searchPool.filter { visionCache[$0.id] == nil }.prefix(80)

        if !missingRecords.isEmpty {
            searchStatusText = "正在本地离线识别候选照片（\(missingRecords.count) 张）..."
            let missingArray = Array(missingRecords)
            let extra = await Task.detached(priority: .userInitiated) {
                Self.extractVisionBatch(records: missingArray)
            }.value
            for (id, rec) in extra {
                visionCache[id] = rec
            }
            indexedCount = visionCache.count
            saveCacheToDisk()
        }

        var scoredResults: [(id: String, score: Int, date: Date)] = []

        for record in searchPool {
            guard let cached = visionCache[record.id] else { continue }
            var score = 0

            for targetTag in intent.visionTags {
                if cached.tags.contains(where: { $0 == targetTag || $0.contains(targetTag) || targetTag.contains($0) }) {
                    score += 2
                }
            }

            if !intent.ocrKeywords.isEmpty && !cached.ocrText.isEmpty {
                for kw in intent.ocrKeywords where cached.ocrText.localizedCaseInsensitiveContains(kw) {
                    score += 5
                }
            }

            if score > 0 {
                scoredResults.append((record.id, score, record.creationDate ?? .distantPast))
            }
        }

        scoredResults.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.date > $1.date
        }

        let finalIDs = Array(scoredResults.prefix(36).map(\.id))
        self.matchedIDs = finalIDs
        self.searchStatusText = finalIDs.isEmpty
            ? "本地视觉索引暂无直接匹配项"
            : "本地视觉索引命中 \(finalIDs.count) 张高相关照片"
        self.isSearching = false
    }

    private static func fallbackLocalIntent(for query: String) -> SearchQueryIntent {
        let cal = Calendar.current
        let now = Date()
        var startDate: Date?
        if query.contains("今天") {
            startDate = cal.startOfDay(for: now)
        } else if query.contains("最近") || query.contains("本周") {
            startDate = cal.date(byAdding: .day, value: -14, to: now)
        } else if query.contains("本月") || query.contains("上个月") {
            startDate = cal.date(byAdding: .day, value: -45, to: now)
        }

        let map: [String: [String]] = [
            "猫": ["cat", "feline"], "狗": ["dog", "canine"], "宠物": ["cat", "dog", "animal"],
            "海": ["sea", "ocean", "beach"], "日落": ["sunset", "sunrise", "sky"],
            "美食": ["food", "dish", "meal", "dessert"], "咖啡": ["coffee", "cup", "drink"],
            "下午茶": ["coffee", "tea", "dessert", "cake"], "花": ["flower", "blossom", "plant"],
            "山": ["mountain", "landscape"], "风景": ["landscape", "nature", "sky", "tree"],
            "夜": ["night", "cityscape"], "车": ["car", "vehicle"], "人": ["person", "people", "portrait"]
        ]
        var tags: [String] = []
        var zhKeys: [String] = []
        for (k, v) in map where query.contains(k) {
            tags.append(contentsOf: v)
            zhKeys.append(k)
        }

        return SearchQueryIntent(
            startDate: startDate,
            endDate: nil,
            isScreenshot: query.contains("截图") ? true : nil,
            isFavorite: query.contains("收藏") ? true : nil,
            hasLocation: (query.contains("定位") || query.contains("旅行")) ? true : nil,
            zhKeywords: zhKeys,
            visionTags: tags,
            ocrKeywords: query.contains("截图") ? [] : [query],
            intentSummary: "本地离线关键词解析",
            usedLLM: false,
            modelUsed: "Apple Vision 离线引擎",
            latencyMs: 0
        )
    }

    private nonisolated static func extractVisionBatch(records: [PhotoMetadataRecord]) -> [String: LocalVisionRecord] {
        let ids = records.map(\.id)
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var assetMap: [String: PHAsset] = [:]
        fetchResult.enumerateObjects { asset, _, _ in
            assetMap[asset.localIdentifier] = asset
        }

        var output: [String: LocalVisionRecord] = [:]

        for record in records {
            guard let asset = assetMap[record.id] else { continue }
            autoreleasepool {
                guard let uiImage = fetchFastThumbnailSync(for: asset, size: CGSize(width: 224, height: 224)),
                      let cgImage = uiImage.cgImage else {
                    return
                }

                var tags: [String] = []
                var ocrText = ""

                let classifyReq = VNClassifyImageRequest()
                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                if (try? handler.perform([classifyReq])) != nil,
                   let results = classifyReq.results {
                    tags = results
                        .filter { $0.confidence > 0.16 }
                        .prefix(12)
                        .map { $0.identifier.lowercased() }
                }

                if record.isScreenshot || tags.contains(where: { $0.contains("document") || $0.contains("text") || $0.contains("screen") }) {
                    let textReq = VNRecognizeTextRequest()
                    textReq.recognitionLevel = .fast
                    textReq.recognitionLanguages = ["zh-Hans", "en-US"]
                    textReq.usesLanguageCorrection = false
                    if (try? handler.perform([textReq])) != nil,
                       let obs = textReq.results {
                        let full = obs.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                        ocrText = String(full.prefix(300))
                    }
                }

                output[record.id] = LocalVisionRecord(tags: tags, ocrText: ocrText)
            }
        }
        return output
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

    private func loadCacheFromDisk() {
        guard let data = try? Data(contentsOf: cacheFileURL),
              let decoded = try? JSONDecoder().decode([String: LocalVisionRecord].self, from: data) else {
            return
        }
        visionCache = decoded
        indexedCount = decoded.count
    }

    private func saveCacheToDisk() {
        let snapshot = visionCache
        let url = cacheFileURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}

// MARK: - AI 相册管家页面（长句拆词记忆联动）

struct PhotoAgentView: View {

    @ObservedObject var photoService: PhotoLibraryService
    @ObservedObject var arkService: ArkAIService
    let onOpenDetail: (String) -> Void

    @StateObject private var searchEngine = LocalSmartSearchEngine()
    @State private var queryText: String = ""
    @State private var selectedForStory: Set<String> = []
    @State private var storyOutput: String?
    @State private var errorMessage: String?

    private let exampleQueries = [
        "帮我找找上次喝下午茶拍的照片",
        "最近的海边、晚霞或风景",
        "包含取件码、账单或发票的截图",
        "可爱的猫狗或小动物",
        "有定位的旅行记录"
    ]

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    private var memoryMatchedIDs: [String] {
        let extra = searchEngine.latestIntent?.zhKeywords ?? []
        return photoService.aiMemory.search(keyword: queryText, extraKeywords: extra)
    }

    private var combinedMatchedIDs: [String] {
        var seen = Set<String>()
        var merged: [String] = []
        for id in (memoryMatchedIDs + searchEngine.matchedIDs) {
            if seen.insert(id).inserted {
                merged.append(id)
            }
        }
        return merged
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                indexStatusCard

                VStack(alignment: .leading, spacing: 10) {
                    Text("自然语言语义搜图（照片零上传，全库本地检索）")
                        .font(.subheadline.weight(.medium))

                    HStack(spacing: 8) {
                        TextField("输入任意口语，如：上次喝下午茶拍的照片...", text: $queryText)
                            .textFieldStyle(.roundedBorder)
                            .submitLabel(.search)
                            .onSubmit { triggerSearch() }

                        Button("搜索") { triggerSearch() }
                            .buttonStyle(.borderedProminent)
                            .disabled(searchEngine.isSearching || queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(exampleQueries, id: \.self) { sample in
                                Button(sample) {
                                    queryText = sample
                                    triggerSearch()
                                }
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color(.secondarySystemBackground), in: Capsule())
                            }
                        }
                    }
                }
                .padding(14)
                .background(Color(.secondarySystemBackground).opacity(0.6), in: RoundedRectangle(cornerRadius: 14))

                if let intent = searchEngine.latestIntent {
                    intentExplanationCard(intent)
                }

                if searchEngine.isSearching {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(searchEngine.searchStatusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if !combinedMatchedIDs.isEmpty || !searchEngine.searchStatusText.isEmpty {
                    HStack {
                        Text(memoryMatchedIDs.isEmpty
                             ? searchEngine.searchStatusText
                             : "AI 深度记忆命中 \(memoryMatchedIDs.count) 项 · 共找到 \(combinedMatchedIDs.count) 项")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !combinedMatchedIDs.isEmpty {
                            Text("点图进工坊 · 右上角勾选多图创作")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !combinedMatchedIDs.isEmpty {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(combinedMatchedIDs, id: \.self) { assetID in
                            let isPicked = selectedForStory.contains(assetID)
                            ZStack(alignment: .topTrailing) {
                                AgentGridThumbnail(assetID: assetID, photoService: photoService)
                                    .onTapGesture { onOpenDetail(assetID) }

                                Button {
                                    toggleStorySelection(assetID)
                                } label: {
                                    Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(isPicked ? Color.accentColor : Color.white)
                                        .shadow(radius: 2)
                                        .padding(6)
                                }
                            }
                        }
                    }
                }

                if !selectedForStory.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("已选 \(selectedForStory.count) 张照片（最多 4 张）", systemImage: "text.book.closed")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Button("清空") {
                                selectedForStory.removeAll()
                                storyOutput = nil
                            }
                            .font(.caption)
                        }

                        Button {
                            generateMultiPhotoStory()
                        } label: {
                            HStack {
                                if arkService.isProcessing {
                                    ProgressView()
                                        .tint(.white)
                                }
                                Text(arkService.isProcessing ? arkService.statusHint : "AI 串联多图生成朋友圈/游记文案")
                                    .font(.subheadline.weight(.medium))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(arkService.isProcessing)

                        if let storyOutput {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(storyOutput)
                                    .font(.subheadline)
                                Button {
                                    UIPasteboard.general.string = storyOutput
                                } label: {
                                    Label("复制文案", systemImage: "doc.on.doc")
                                        .font(.caption.weight(.medium))
                                }
                            }
                            .padding(12)
                            .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    .padding(14)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("AI 相册管家")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            searchEngine.buildIncrementalIndex(using: photoService.metadataIndex)
        }
        .alert("提示", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var indexStatusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(
                    searchEngine.isIndexing
                        ? "正在后台建立本地离线视觉索引..."
                        : "本地视觉索引已就绪（已缓存 \(searchEngine.indexedCount) 张特征）",
                    systemImage: "cpu"
                )
                .font(.caption.weight(.medium))
                Spacer()
                if !searchEngine.isIndexing {
                    Button("增量更新") {
                        searchEngine.buildIncrementalIndex(using: photoService.metadataIndex)
                    }
                    .font(.caption)
                }
            }

            if searchEngine.isIndexing {
                ProgressView(value: searchEngine.indexProgress)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    private func intentExplanationCard(_ intent: SearchQueryIntent) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: intent.usedLLM ? "checkmark.seal.fill" : "bolt.fill")
                    .foregroundStyle(intent.usedLLM ? .green : .orange)
                Text(intent.usedLLM
                     ? "大模型纯文本解析（\(intent.modelUsed) · \(String(format: "%.1f", Double(intent.latencyMs) / 1000.0))s · 零图片上传）"
                     : "本地规则解析（离线模式）")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Text("理解条件：\(intent.intentSummary)")
                .font(.caption)

            if !intent.zhKeywords.isEmpty {
                Text("记忆库拆词：\(intent.zhKeywords.prefix(6).joined(separator: "、"))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if !intent.visionTags.isEmpty {
                Text("视觉特征词：\(intent.visionTags.prefix(8).joined(separator: ", "))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.blue.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func triggerSearch() {
        selectedForStory.removeAll()
        storyOutput = nil
        Task {
            await searchEngine.search(
                query: queryText,
                using: photoService.metadataIndex,
                arkService: arkService
            )
        }
    }

    private func toggleStorySelection(_ id: String) {
        if selectedForStory.contains(id) {
            selectedForStory.remove(id)
        } else if selectedForStory.count < 4 {
            selectedForStory.insert(id)
        }
    }

    private func generateMultiPhotoStory() {
        let ids = Array(selectedForStory)
        let prompt = """
        请结合这 \(ids.count) 张照片的画面内容与氛围，写一段自然真诚、有画面感的朋友圈或小红书图文配文（100字以内，附带 3 个合适的话题标签）。
        """
        Task {
            do {
                storyOutput = try await arkService.summarizeMultipleAssets(assetIDs: ids, userPrompt: prompt)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct AgentGridThumbnail: View {

    let assetID: String
    @ObservedObject var photoService: PhotoLibraryService

    @State private var image: UIImage?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.12))
            .aspectRatio(1, contentMode: .fit)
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
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .onAppear {
                guard image == nil, let asset = photoService.asset(for: assetID) else { return }
                requestID = photoService.thumbnailLoader.requestThumbnail(
                    for: asset,
                    targetSize: CGSize(width: 300, height: 300)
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
