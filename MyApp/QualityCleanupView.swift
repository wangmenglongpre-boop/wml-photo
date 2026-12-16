import SwiftUI
import Photos
import UIKit

// MARK: - 智能质量体检与清理工作台（Phase 1.1）

struct QualityCleanupView: View {

    @ObservedObject var photoService: PhotoLibraryService
    @ObservedObject var analyzer: PhotoQualityAnalyzer

    @State private var selectedTab: QualityCleanupTab = .blurryOrDark
    @State private var selectedIDs: Set<String> = []
    @State private var statusMessage: String?

    var body: some View {
        VStack(spacing: 12) {
            // 相似照片留优去重入口卡片
            NavigationLink {
                SimilarPhotoFinderView(photoService: photoService)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "square.on.square.dashed")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("相似照片留优去重")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("本地识别连拍与重复构图，自动保留最佳画质")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
            .padding(.horizontal)

            // 顶部体检控制卡片
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(analyzer.isAnalyzing ? "正在本地执行 Vision 质量分析..." : "Vision 本地质量引擎就绪")
                        .font(.headline)
                    Text(analyzer.isAnalyzing
                         ? "已分析 \(analyzer.analyzedCount) / \(analyzer.totalTargetCount) 张（已自动保护收藏照片）"
                         : "废片 \(analyzer.issueItems.count) 张 · 连拍 \(analyzer.similarGroups.count) 组 · 截图 \(analyzer.screenshotItems.count) 张")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button(analyzer.isAnalyzing ? "分析中" : "开始体检") {
                    selectedIDs.removeAll()
                    statusMessage = nil
                    analyzer.analyze(using: photoService.metadataIndex, limit: 300)
                }
                .buttonStyle(.borderedProminent)
                .disabled(analyzer.isAnalyzing || photoService.metadataIndex.isIndexing)
            }
            .padding()
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)

            if analyzer.isAnalyzing {
                ProgressView(value: analyzer.progress)
                    .padding(.horizontal)
            }

            // 分类切换栏
            Picker("体检分类", selection: $selectedTab) {
                ForEach(QualityCleanupTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            // 候选列表区
            ScrollView {
                LazyVStack(spacing: 12) {
                    switch selectedTab {
                    case .blurryOrDark:
                        if analyzer.issueItems.isEmpty {
                            emptyTipView("点击右上角「开始体检」，检测虚焦、过暗与过曝照片")
                        } else {
                            ForEach(analyzer.issueItems) { item in
                                IssuePhotoRow(
                                    item: item,
                                    photoService: photoService,
                                    isSelected: selectedIDs.contains(item.id),
                                    onToggle: { toggleSelection(item.id) }
                                )
                            }
                        }

                    case .similarBurst:
                        if analyzer.similarGroups.isEmpty {
                            emptyTipView("暂无检测到相似或连拍照片组")
                        } else {
                            ForEach(analyzer.similarGroups) { group in
                                SimilarClusterCard(
                                    group: group,
                                    photoService: photoService,
                                    selectedIDs: $selectedIDs
                                )
                            }
                        }

                    case .screenshots:
                        if analyzer.screenshotItems.isEmpty {
                            emptyTipView("暂无检测到屏幕截图")
                        } else {
                            ForEach(analyzer.screenshotItems) { item in
                                IssuePhotoRow(
                                    item: item,
                                    photoService: photoService,
                                    isSelected: selectedIDs.contains(item.id),
                                    onToggle: { toggleSelection(item.id) }
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 80)
            }
        }
        .navigationTitle("智能体检")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    SimilarPhotoFinderView(photoService: photoService)
                } label: {
                    Text("相似去重")
                        .font(.subheadline.weight(.medium))
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) {
            if !selectedIDs.isEmpty {
                Button {
                    Task {
                        do {
                            let count = selectedIDs.count
                            try await analyzer.deleteAssets(withIdentifiers: Array(selectedIDs))
                            selectedIDs.removeAll()
                            statusMessage = "已安全移入相册「最近删除」\(count) 张照片"
                        } catch {
                            statusMessage = "已取消清理或权限受限"
                        }
                    }
                } label: {
                    Text("安全清理选中项 (\(selectedIDs.count) 张)")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .padding(.horizontal)
                .padding(.bottom, 8)
                .background(.ultraThinMaterial)
            }
        }
        .alert("操作提示", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(statusMessage ?? "")
        }
        .onChange(of: analyzer.isAnalyzing) { _, analyzing in
            // 分析完成后自动预选明显废片与连拍副片（敏感隐私截图绝不自动勾选）
            if !analyzing {
                var autoSelect = Set<String>()
                for issue in analyzer.issueItems { autoSelect.insert(issue.id) }
                for group in analyzer.similarGroups {
                    for dupID in group.duplicateAssetIDs { autoSelect.insert(dupID) }
                }
                selectedIDs = autoSelect
            }
        }
    }

    private func toggleSelection(_ id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func emptyTipView(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
    }
}

// MARK: - 单张问题照片行

private struct IssuePhotoRow: View {

    let item: QualityIssueItem
    @ObservedObject var photoService: PhotoLibraryService
    let isSelected: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            CachedAssetThumbnail(assetID: item.id, photoService: photoService)
                .frame(width: 68, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.reason)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(item.isSensitive ? .red : .primary)

                    if item.isSensitive {
                        Text("隐私保护")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.red.opacity(0.15))
                            .foregroundStyle(.red)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                }

                if let date = item.creationDate {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button(action: onToggle) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isSelected ? .red : .secondary)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - 连拍/相似照片组卡片

private struct SimilarClusterCard: View {

    let group: SimilarClusterGroup
    @ObservedObject var photoService: PhotoLibraryService
    @Binding var selectedIDs: Set<String>

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("发现 \(group.duplicateAssetIDs.count + 1) 张相似照片（已自动保留清晰度最高 1 张）")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    // 推荐保留的最清晰照片
                    ZStack(alignment: .bottom) {
                        CachedAssetThumbnail(assetID: group.bestAssetID, photoService: photoService)
                            .frame(width: 90, height: 90)
                        Text("推荐保留")
                            .font(.caption2.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.85))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 90, height: 90)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    // 可勾选清理的相似副片
                    ForEach(group.duplicateAssetIDs, id: \.self) { dupID in
                        let checked = selectedIDs.contains(dupID)
                        ZStack(alignment: .topTrailing) {
                            CachedAssetThumbnail(assetID: dupID, photoService: photoService)
                                .frame(width: 90, height: 90)
                                .opacity(checked ? 0.75 : 1.0)

                            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(checked ? .red : .white)
                                .shadow(radius: 2)
                                .padding(6)
                        }
                        .frame(width: 90, height: 90)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .onTapGesture {
                            if checked {
                                selectedIDs.remove(dupID)
                            } else {
                                selectedIDs.insert(dupID)
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - 复用 PhotoThumbnailLoader 的缓存缩略图视图

private struct CachedAssetThumbnail: View {

    let assetID: String
    @ObservedObject var photoService: PhotoLibraryService

    @State private var image: UIImage?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.secondary.opacity(0.15)
            }
        }
        .clipped()
        .onAppear {
            guard image == nil, let asset = photoService.asset(for: assetID) else { return }
            requestID = photoService.thumbnailLoader.requestThumbnail(
                for: asset,
                targetSize: CGSize(width: 240, height: 240)
            ) { fetched, _ in
                if let fetched {
                    self.image = fetched
                }
            }
        }
        .onDisappear {
            photoService.thumbnailLoader.cancelRequest(requestID)
            requestID = PHInvalidImageRequestID
        }
    }
}
