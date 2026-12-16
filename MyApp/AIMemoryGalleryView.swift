import SwiftUI
import Photos
import AVKit
import UIKit

// MARK: - 当日图影聚类模型（同时包含当天拍摄的照片与视频）

struct DailyMomentCluster: Identifiable, Hashable {
    let id: String
    let date: Date
    let assetIDs: [String]
    let photoCount: Int
    let videoCount: Int
    let hasLocation: Bool
}

// MARK: - AI 记忆馆与智能时光回忆（Phase 3.1 + 端云混合导演剪辑）

struct AIMemoryGalleryView: View {

    @ObservedObject var photoService: PhotoLibraryService
    @ObservedObject var memoryStore: PhotoAIMemoryStore
    @ObservedObject var arkService: ArkAIService
    let onOpenDetail: (String) -> Void

    @State private var selectedTag: String = "全部"
    @State private var dailyMoments: [DailyMomentCluster] = []
    @State private var isScanningMoments = false
    @State private var activeMomentCluster: DailyMomentCluster?
    @State private var showClearConfirm = false
    @State private var alertMessage: String?

    private var topTags: [String] {
        var counts: [String: Int] = [:]
        for item in memoryStore.sortedMemories {
            for tag in item.sceneTags { counts[tag, default: 0] += 1 }
        }
        return counts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(12)
            .map(\.key)
    }

    private var filteredMemories: [StoredMediaMemory] {
        let all = memoryStore.sortedMemories
        if selectedTag == "全部" { return all }
        if selectedTag == "视频解读" { return all.filter(\.isVideo) }
        return all.filter { $0.sceneTags.contains(selectedTag) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                privacyStorageBanner
                smartMomentsSection

                if !memoryStore.sortedDailyMemories.isEmpty {
                    savedDailyChronicleSection
                }

                savedMemoriesSection
            }
            .padding()
        }
        .navigationTitle("AI 记忆馆")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if memoryStore.totalSavedCount > 0 || !memoryStore.sortedDailyMemories.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label("清空记忆", systemImage: "trash")
                    }
                }
            }
        }
        .onAppear { loadDailyMediaClusters() }
        .sheet(item: $activeMomentCluster) { cluster in
            DailyMomentStudioSheet(
                cluster: cluster,
                photoService: photoService,
                memoryStore: memoryStore,
                arkService: arkService
            )
        }
        .confirmationDialog(
            "确定清空全部本地 AI 记忆与手账吗？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("清空全部 AI 记忆（不影响手机原图）", role: .destructive) {
                memoryStore.clearAll()
                selectedTag = "全部"
            }
            Button("取消", role: .cancel) {}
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

    private var privacyStorageBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield.fill")
                .font(.title2)
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 3) {
                Text("本地沙盒记忆库 · \(memoryStore.totalSavedCount) 项影像 · \(memoryStore.sortedDailyMemories.count) 篇手账")
                    .font(.subheadline.weight(.semibold))
                Text("仅存储脱敏后的文字标签与回忆录（占用 \(memoryStore.storageSizeText)），点击卡片可 0 秒秒开。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private var smartMomentsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("智能时光回忆（当日图影聚类）", systemImage: "sparkles.rectangle.stack")
                    .font(.headline)
                Spacer()
                if isScanningMoments { ProgressView().controlSize(.small) }
            }

            if dailyMoments.isEmpty && !isScanningMoments {
                Text("暂无单日拍摄 2 项以上的照片/视频组合。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(dailyMoments) { moment in
                            momentCard(moment)
                        }
                    }
                }
            }
        }
    }

    private func momentCard(_ moment: DailyMomentCluster) -> some View {
        let savedRecord = memoryStore.dailyMemory(for: moment.id)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(moment.date.formatted(date: .abbreviated, time: .omitted))
                    .font(.subheadline.weight(.semibold))
                if moment.hasLocation {
                    Image(systemName: "location.fill")
                        .font(.caption2)
                        .foregroundStyle(.blue)
                }
                Spacer()
                if savedRecord != nil {
                    Text("✓ 已存手账")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                }
            }

            Text("当日共 \(moment.photoCount) 张照片 · \(moment.videoCount) 段视频")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                ForEach(Array(moment.assetIDs.prefix(4)), id: \.self) { id in
                    MemorySquareThumbnail(assetID: id, photoService: photoService, size: 64)
                }
            }

            Button {
                activeMomentCluster = moment
            } label: {
                Label(
                    savedRecord == nil ? "AI 挑片并生成海报/大片" : "查看或重新创作海报/大片",
                    systemImage: "wand.and.stars"
                )
                .font(.caption.weight(.medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(12)
        .frame(width: 292)
        .background(Color(.secondarySystemBackground).opacity(0.8), in: RoundedRectangle(cornerRadius: 14))
    }

    private var savedDailyChronicleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("已保存的 AI 时光手账（\(memoryStore.sortedDailyMemories.count)）", systemImage: "book.closed.fill")
                .font(.headline)

            ForEach(memoryStore.sortedDailyMemories) { daily in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(daily.title)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(daily.dateDisplay)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Button {
                            memoryStore.removeDailyMemory(dateKey: daily.dateKey)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(daily.story)
                        .font(.caption)

                    HStack(spacing: 6) {
                        ForEach(daily.selectedAssetIDs, id: \.self) { id in
                            MemorySquareThumbnail(assetID: id, photoService: photoService, size: 54)
                                .onTapGesture { onOpenDetail(id) }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            if daily.hasSavedPoster {
                                Label("海报已存相册", systemImage: "photo.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                            }
                            if daily.hasSavedVideo {
                                Label("大片已存相册", systemImage: "video.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                }
                .padding(12)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var savedMemoriesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("已理解影像档案（\(filteredMemories.count)）", systemImage: "brain.head.profile")
                .font(.headline)

            if !memoryStore.sortedMemories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        tagFilterChip(title: "全部")
                        if memoryStore.sortedMemories.contains(where: \.isVideo) {
                            tagFilterChip(title: "视频解读")
                        }
                        ForEach(topTags, id: \.self) { tag in
                            tagFilterChip(title: tag)
                        }
                    }
                }
            }

            if filteredMemories.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("暂无匹配的 AI 记忆")
                        .font(.subheadline.weight(.medium))
                    Text("在首页点开照片/视频理解，或点击上方「AI 挑片并生成海报/大片」后会自动收录到这里。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .background(Color(.secondarySystemBackground).opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(filteredMemories) { item in
                        memoryItemCard(item)
                    }
                }
            }
        }
    }

    private func tagFilterChip(title: String) -> some View {
        let isSelected = (selectedTag == title)
        return Button {
            selectedTag = title
        } label: {
            Text(title == "全部" || title == "视频解读" ? title : "# \(title)")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? Color.accentColor : Color(.secondarySystemBackground), in: Capsule())
                .foregroundStyle(isSelected ? Color.white : Color.primary)
        }
    }

    private func memoryItemCard(_ item: StoredMediaMemory) -> some View {
        HStack(alignment: .top, spacing: 12) {
            MemorySquareThumbnail(assetID: item.assetID, photoService: photoService, size: 84)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if !item.sceneTags.isEmpty {
                        Text(item.sceneTags.prefix(3).map { "#\($0)" }.joined(separator: " "))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        memoryStore.remove(assetID: item.assetID)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Text(item.description)
                    .font(.caption)
                    .lineLimit(2)

                if !item.socialCaption.isEmpty {
                    Text("“\(item.socialCaption)”")
                        .font(.caption2.italic())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text("模型：\(item.modelUsed) · \(item.savedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture { onOpenDetail(item.assetID) }
    }

    private func loadDailyMediaClusters() {
        guard !isScanningMoments else { return }
        isScanningMoments = true
        Task {
            let clusters = await Task.detached(priority: .userInitiated) {
                Self.fetchRecentDailyClusters()
            }.value
            self.dailyMoments = clusters
            self.isScanningMoments = false
        }
    }

    private nonisolated static func fetchRecentDailyClusters() -> [DailyMomentCluster] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 500
        options.predicate = NSPredicate(
            format: "mediaType == %d || mediaType == %d",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue
        )

        let fetchResult = PHAsset.fetchAssets(with: options)
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")

        struct RawItem {
            let id: String
            let date: Date
            let isVideo: Bool
            let hasLocation: Bool
        }

        var byDay: [Date: [RawItem]] = [:]

        fetchResult.enumerateObjects { asset, _, _ in
            guard let date = asset.creationDate else { return }
            if asset.mediaType == .image && asset.mediaSubtypes.contains(.photoScreenshot) { return }
            let dayStart = calendar.startOfDay(for: date)
            byDay[dayStart, default: []].append(
                RawItem(
                    id: asset.localIdentifier,
                    date: date,
                    isVideo: asset.mediaType == .video,
                    hasLocation: asset.location != nil
                )
            )
        }

        return byDay
            .filter { $0.value.count >= 2 }
            .sorted { $0.key > $1.key }
            .prefix(8)
            .map { dayDate, items in
                let sorted = items.sorted { $0.date < $1.date }
                let pCount = sorted.filter { !$0.isVideo }.count
                let vCount = sorted.filter(\.isVideo).count
                return DailyMomentCluster(
                    id: formatter.string(from: dayDate),
                    date: dayDate,
                    assetIDs: sorted.map(\.id),
                    photoCount: pCount,
                    videoCount: vCount,
                    hasLocation: sorted.contains(where: \.hasLocation)
                )
            }
    }
}

// MARK: - 当日 AI 智能挑片、Seedream 海报优化 & 端云混合导演剪辑工作台

private struct DailyMomentStudioSheet: View {

    let cluster: DailyMomentCluster
    @ObservedObject var photoService: PhotoLibraryService
    @ObservedObject var memoryStore: PhotoAIMemoryStore
    @ObservedObject var arkService: ArkAIService

    @Environment(\.dismiss) private var dismiss

    @State private var curation: DailyMomentCuration?
    @State private var editableTitle: String = ""
    @State private var editableStory: String = ""
    @State private var editableVideoPrompt: String = ""
    @State private var loadedHeroImages: [String: UIImage] = [:]

    @State private var renderedPoster: UIImage?
    @State private var seedreamPoster: GeneratedImagePreview?
    @State private var isComparingBasePoster = false
    @State private var selectedStyleIndex = 0

    @State private var videoPreview: GeneratedVideoPreview?
    @State private var videoPlayer: AVPlayer?
    @State private var isLinkedSaved = false
    @State private var savedPosterFlag = false
    @State private var savedVideoFlag = false
    @State private var alertTitle = ""
    @State private var alertMessage: String?

    private let posterStyles: [(label: String, prompt: String)] = [
        ("电影杂志感", "保持原有照片人物特征与文字布局，升级为高级电影感时尚杂志内页海报，光影柔和通透，质感细腻"),
        ("水彩手账风", "保持原有照片构图与文字清晰可读，转换为温暖治愈系水彩手账插画海报风格，纸张肌理自然"),
        ("复古胶片风", "保持原有照片内容与文字排版，增添富士复古胶片色调与文艺画报装饰元素，氛围感十足")
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    dayOverviewHeader

                    if arkService.isProcessing {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(arkService.statusHint)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    }

                    if let curation {
                        curatedSelectionSection(curation)
                        posterStudioSection(curation)
                        videoStudioSection(curation)
                        linkedSaveSection(curation)
                    } else if !arkService.isProcessing {
                        VStack(spacing: 12) {
                            Text("视觉大模型将自动理解当日照片与视频，挑出精彩瞬间生成图文海报，并支持「动漫化动态开场 + 真实图影混剪大片」。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)

                            Button {
                                runAICuration()
                            } label: {
                                Label("开始 AI 理解并智能挑片", systemImage: "sparkles")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(14)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                .padding()
            }
            .navigationTitle("AI 时光创作工坊")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        cleanupVideo()
                        dismiss()
                    }
                }
                if curation != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("重新挑片") { runAICuration() }
                            .disabled(arkService.isProcessing)
                    }
                }
            }
            .onAppear { if curation == nil { runAICuration() } }
            .onDisappear { cleanupVideo() }
            .alert(alertTitle, isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("好的", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    private var dayOverviewHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(cluster.date.formatted(date: .long, time: .omitted))
                    .font(.headline)
                Spacer()
                Text("共 \(cluster.photoCount) 照 · \(cluster.videoCount) 视频")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(cluster.assetIDs, id: \.self) { id in
                        let isSelected = curation?.selectedAssetIDs.contains(id) ?? false
                        MemorySquareThumbnail(assetID: id, photoService: photoService, size: 54)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 2.5)
                            )
                    }
                }
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func curatedSelectionSection(_ item: DailyMomentCuration) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("AI 已精选 \(item.selectedAssetIDs.count) 项有意义画面", systemImage: "checkmark.seal.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                Spacer()
                Text("\(String(format: "%.1f", Double(item.latencyMs) / 1000.0))s")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Text("挑片理由：\(item.selectionReason)")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("手账标题", text: $editableTitle)
                .textFieldStyle(.roundedBorder)
                .font(.subheadline.weight(.semibold))
                .onChange(of: editableTitle) { _, _ in renderEditorialPoster(curation: item) }

            TextField("回忆录正文", text: $editableStory, axis: .vertical)
                .lineLimit(2...5)
                .textFieldStyle(.roundedBorder)
                .font(.subheadline)
                .onChange(of: editableStory) { _, _ in renderEditorialPoster(curation: item) }
        }
        .padding(14)
        .background(Color(.secondarySystemBackground).opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
    }

    private func posterStudioSection(_ item: DailyMomentCuration) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("杂志风图文海报", systemImage: "photo.artframe")
                    .font(.headline)
                Spacer()
                if seedreamPoster != nil {
                    Text("长按对比原生底图")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Button("刷新排版") { renderEditorialPoster(curation: item) }
                        .font(.caption)
                }
            }

            if let renderedPoster {
                let activeImg = (seedreamPoster != nil && !isComparingBasePoster)
                    ? seedreamPoster!.image
                    : renderedPoster

                ZStack(alignment: .topLeading) {
                    Image(uiImage: activeImg)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .onLongPressGesture(minimumDuration: 0.1, pressing: { pressing in
                            isComparingBasePoster = pressing
                        }, perform: {})

                    Text(seedreamPoster != nil && !isComparingBasePoster ? "Seedream AI 优化版" : "本地原生排版")
                        .font(.caption2.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(8)
                }

                if let sp = seedreamPoster {
                    HStack {
                        Text("✓ 已由 \(sp.modelUsed) 优化 · 耗时 \(String(format: "%.1f", Double(sp.latencyMs) / 1000.0))s")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("恢复原生底图") {
                            seedreamPoster = nil
                            savedPosterFlag = false
                            isLinkedSaved = false
                        }
                        .font(.caption2.weight(.medium))
                    }
                }

                HStack(spacing: 8) {
                    ForEach(posterStyles.indices, id: \.self) { idx in
                        Button(posterStyles[idx].label) {
                            selectedStyleIndex = idx
                        }
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            selectedStyleIndex == idx ? Color.accentColor : Color(.tertiarySystemBackground),
                            in: Capsule()
                        )
                        .foregroundStyle(selectedStyleIndex == idx ? Color.white : Color.primary)
                    }
                }

                Button {
                    optimizePosterWithSeedream(basePoster: renderedPoster)
                } label: {
                    Label(
                        seedreamPoster == nil ? "一键 Seedream AI 优化海报" : "重新生成 Seedream 优化海报",
                        systemImage: "sparkles"
                    )
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .disabled(arkService.isProcessing)
            } else {
                HStack {
                    ProgressView()
                    Text("正在合成高清图文海报...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemBackground).opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 2 + 1 混合导演剪辑视频工作区（支持全员人像自动动漫化开场 + 真实图影混剪）

    private func videoStudioSection(_ item: DailyMomentCuration) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("AI 导演混剪回忆大片（1080P）", systemImage: "film.stack")
                .font(.headline)

            HStack(spacing: 10) {
                MemorySquareThumbnail(assetID: item.heroAssetID, photoService: photoService, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Label(
                        item.hasFaceFreeHero ? "无脸风景首帧 · 端云混合导演剪辑" : "人物合影智能转译 · 端云混合导演剪辑",
                        systemImage: "wand.and.rays"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.blue)

                    Text(
                        item.hasFaceFreeHero
                        ? "Seedance 生成 5s 动态片头 + 本地自动混剪 \(item.selectedAssetIDs.count) 项真实合影与实拍视频。"
                        : "自动将片头首帧转为二次元动画剧照绕开风控，Seedance 生成动态开场后无缝混剪真实合影。"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

            TextField("片头动态视频画面描述", text: $editableVideoPrompt, axis: .vertical)
                .lineLimit(2...3)
                .textFieldStyle(.roundedBorder)
                .font(.caption)

            if let videoPreview, let videoPlayer {
                VideoPlayer(player: videoPlayer)
                    .frame(height: 290)
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                Text(videoPreview.optimizedPrompt)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))

                Text("✓ 回忆大片已就绪 · 总耗时 \(String(format: "%.1f", Double(videoPreview.latencyMs) / 1000.0))s")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Button {
                generateHybridDirectorCut(for: item)
            } label: {
                Label(
                    videoPreview == nil ? "一键生成 AI 动态开场 + 真实图影混剪大片" : "重新生成回忆大片",
                    systemImage: "play.circle.fill"
                )
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)
            .disabled(arkService.isProcessing || editableVideoPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(14)
        .background(Color(.secondarySystemBackground).opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
    }

    private func linkedSaveSection(_ item: DailyMomentCuration) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("确认满意后，一键将当前海报/回忆大片存入 iPhone 相册，并同步收录进「AI 记忆馆」与「AI 相册管家」索引：")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                performLinkedSave(curation: item)
            } label: {
                Label(
                    isLinkedSaved ? "已完成联动保存（相册 + AI 记忆库）" : "联动保存到 iPhone 相册与 AI 记忆库",
                    systemImage: isLinkedSaved ? "checkmark.circle.fill" : "square.and.arrow.down.on.square.fill"
                )
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(isLinkedSaved ? .green : .accentColor)
            .disabled(arkService.isProcessing || (renderedPoster == nil && videoPreview == nil))
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func runAICuration() {
        isLinkedSaved = false
        savedPosterFlag = false
        savedVideoFlag = false
        seedreamPoster = nil
        cleanupVideo()

        Task {
            do {
                let dateStr = cluster.date.formatted(date: .long, time: .omitted)
                let result = try await arkService.curateDailyMoment(assetIDs: cluster.assetIDs, dateString: dateStr)
                self.curation = result
                self.editableTitle = result.title
                self.editableStory = result.story
                self.editableVideoPrompt = result.videoPrompt

                var idsToPreload = Set(result.selectedAssetIDs)
                if !result.heroAssetID.isEmpty {
                    idsToPreload.insert(result.heroAssetID)
                }
                await preloadHighResImages(for: Array(idsToPreload))
                renderEditorialPoster(curation: result)
            } catch {
                alertTitle = "AI 挑片失败"
                alertMessage = error.localizedDescription
            }
        }
    }

    private func preloadHighResImages(for ids: [String]) async {
        var map: [String: UIImage] = [:]
        for id in ids {
            if let data = await ArkAIService.preparePrivacySafeThumbnailOrVideoFrame(for: id, maxDimension: 1024),
               let img = UIImage(data: data) {
                map[id] = img
            }
        }
        self.loadedHeroImages = map
    }

    private func renderEditorialPoster(curation: DailyMomentCuration) {
        let images = curation.selectedAssetIDs.compactMap { loadedHeroImages[$0] }
        guard !images.isEmpty else { return }

        let posterView = EditorialPosterCanvas(
            dateText: cluster.date.formatted(date: .abbreviated, time: .omitted),
            title: editableTitle.isEmpty ? curation.title : editableTitle,
            story: editableStory.isEmpty ? curation.story : editableStory,
            tags: curation.tags,
            images: images
        )

        let renderer = ImageRenderer(content: posterView)
        renderer.scale = 3.0
        if let uiImage = renderer.uiImage {
            self.renderedPoster = uiImage
        }
    }

    private func optimizePosterWithSeedream(basePoster: UIImage) {
        let prompt = posterStyles[selectedStyleIndex].prompt
        Task {
            do {
                let preview = try await arkService.enhancePosterWithSeedream(posterImage: basePoster, stylePrompt: prompt)
                self.seedreamPoster = preview
                self.savedPosterFlag = false
                self.isLinkedSaved = false
            } catch {
                alertTitle = "Seedream 海报优化失败"
                alertMessage = error.localizedDescription
            }
        }
    }

    private func generateHybridDirectorCut(for item: DailyMomentCuration) {
        let prompt = editableVideoPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }

        Task {
            do {
                cleanupVideo()
                let preview = try await arkService.generateHybridMemoryVideo(
                    curation: item,
                    userVideoPrompt: prompt,
                    title: editableTitle.isEmpty ? item.title : editableTitle,
                    dateText: cluster.date.formatted(date: .abbreviated, time: .omitted)
                )
                self.videoPreview = preview
                let player = AVPlayer(url: preview.fileURL)
                self.videoPlayer = player
                player.play()
                self.isLinkedSaved = false
            } catch {
                alertTitle = "回忆大片生成失败"
                alertMessage = error.localizedDescription
            }
        }
    }

    private func performLinkedSave(curation: DailyMomentCuration) {
        Task {
            do {
                var savedItemsDesc: [String] = []
                let activePoster = seedreamPoster?.image ?? renderedPoster
                if let poster = activePoster, !savedPosterFlag {
                    try await arkService.saveImageToLibrary(poster)
                    savedPosterFlag = true
                    savedItemsDesc.append(seedreamPoster != nil ? "Seedream AI 优化海报" : "杂志风图文海报")
                }
                if let video = videoPreview, !savedVideoFlag {
                    try await arkService.saveVideoToLibrary(at: video.fileURL)
                    savedVideoFlag = true
                    savedItemsDesc.append("AI 导演混剪回忆大片")
                }

                let dailyRecord = SavedDailyMemory(
                    dateKey: cluster.id,
                    dateDisplay: cluster.date.formatted(date: .abbreviated, time: .omitted),
                    title: editableTitle.isEmpty ? curation.title : editableTitle,
                    story: editableStory.isEmpty ? curation.story : editableStory,
                    tags: curation.tags,
                    selectedAssetIDs: curation.selectedAssetIDs,
                    selectionReason: curation.selectionReason,
                    hasSavedPoster: savedPosterFlag,
                    hasSavedVideo: savedVideoFlag,
                    savedAt: Date()
                )
                memoryStore.saveDailyMemory(dailyRecord, modelUsed: curation.modelUsed)
                isLinkedSaved = true

                alertTitle = "联动保存成功"
                alertMessage = savedItemsDesc.isEmpty
                    ? "AI 时光手账已更新至记忆库。"
                    : "已将「\(savedItemsDesc.joined(separator: " + "))」保存到 iPhone 相册，并同步关联到 AI 记忆库与搜图索引。"
            } catch {
                alertTitle = "保存失败"
                alertMessage = error.localizedDescription
            }
        }
    }

    private func cleanupVideo() {
        videoPlayer?.pause()
        videoPlayer = nil
        if let url = videoPreview?.fileURL {
            try? FileManager.default.removeItem(at: url)
        }
        videoPreview = nil
    }
}

// MARK: - 杂志风图文海报渲染画布

private struct EditorialPosterCanvas: View {

    let dateText: String
    let title: String
    let story: String
    let tags: [String]
    let images: [UIImage]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(dateText.uppercased())
                    .font(.caption.weight(.bold))
                    .tracking(1.2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("WML-PHOTO · AI 时光手账")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.tertiary)
            }

            Text(title)
                .font(.title2.weight(.bold))

            collageGrid

            Text(story)
                .font(.subheadline)
                .lineSpacing(5)

            if !tags.isEmpty {
                HStack(spacing: 8) {
                    ForEach(tags, id: \.self) { tag in
                        Text("# \(tag)")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.06), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 380)
        .background(Color(red: 0.985, green: 0.98, blue: 0.965))
    }

    @ViewBuilder
    private var collageGrid: some View {
        if images.count == 1 {
            posterPhoto(images[0], height: 240)
        } else if images.count == 2 {
            HStack(spacing: 8) {
                posterPhoto(images[0], height: 180)
                posterPhoto(images[1], height: 180)
            }
        } else if images.count == 3 {
            VStack(spacing: 8) {
                posterPhoto(images[0], height: 180)
                HStack(spacing: 8) {
                    posterPhoto(images[1], height: 130)
                    posterPhoto(images[2], height: 130)
                }
            }
        } else {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    posterPhoto(images[0], height: 145)
                    posterPhoto(images[1], height: 145)
                }
                HStack(spacing: 8) {
                    posterPhoto(images[2], height: 145)
                    posterPhoto(images[3], height: 145)
                }
            }
        }
    }

    private func posterPhoto(_ image: UIImage, height: CGFloat) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - 复用缓存的正方形缩略图

private struct MemorySquareThumbnail: View {

    let assetID: String
    @ObservedObject var photoService: PhotoLibraryService
    let size: CGFloat

    @State private var image: UIImage?
    @State private var isVideo = false
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.15))
            .frame(width: size, height: size)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isVideo {
                    Image(systemName: "video.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(Color.black.opacity(0.65), in: Circle())
                        .padding(4)
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .onAppear {
                guard image == nil, let asset = photoService.asset(for: assetID) else { return }
                isVideo = (asset.mediaType == .video)
                requestID = photoService.thumbnailLoader.requestThumbnail(
                    for: asset,
                    targetSize: CGSize(width: size * 2.5, height: size * 2.5)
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
