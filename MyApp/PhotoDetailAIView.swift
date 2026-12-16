import SwiftUI
import Photos
import AVKit
import UIKit

// MARK: - 单张照片/视频 AI 理解与创作工作台（含本地人脸预警、转动漫再生成视频与记忆秒开）

struct PhotoDetailAIView: View {

    let assetID: String
    @ObservedObject var photoService: PhotoLibraryService
    @ObservedObject var arkService: ArkAIService

    @State private var previewImage: UIImage?
    @State private var isCloudOnly = false
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    @State private var insight: ArkMediaInsight?
    @State private var customPrompt: String = ""
    @FocusState private var isPromptFocused: Bool

    @State private var editedPreview: GeneratedImagePreview?
    @State private var isImageSaved = false
    @State private var isComparingOriginal = false

    @State private var videoPreview: GeneratedVideoPreview?
    @State private var videoPlayer: AVPlayer?
    @State private var isVideoSaved = false

    @State private var showFaceWarningDialog = false
    @State private var alertTitle: String = ""
    @State private var alertMessage: String?
    @State private var showConfigSheet = false

    private let quickPrompts = [
        "让画面自然动起来，光影缓慢流动",
        "增强胶片暖色调，提升画面通透感",
        "转换为治愈系日漫手绘插画风格",
        "保留主体细节，背景柔美虚化，商业大片质感"
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                previewHeader
                modelStatusCard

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

                visionInsightSection
                creativeStudioSection

                if let editedPreview {
                    imagePreviewResultCard(editedPreview)
                }

                if let videoPreview {
                    videoPreviewResultCard(videoPreview)
                }
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("AI 影像工坊")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showConfigSheet = true
                } label: {
                    Label("模型配置", systemImage: "slider.horizontal.3")
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    isPromptFocused = false
                }
            }
        }
        .sheet(isPresented: $showConfigSheet) {
            ArkConfigSheet()
        }
        .confirmationDialog(
            "本地离线检测发现真人正脸，直接生成视频可能触发云端隐私拦截",
            isPresented: $showFaceWarningDialog,
            titleVisibility: .visible
        ) {
            Button("先转为日漫插画风格（推荐，可绕开真人拦截）") {
                customPrompt = "转换为治愈系日漫手绘插画风格"
                runImageEditPreview()
            }
            Button("仍要尝试直接生成视频") {
                runVideoPreview()
            }
            Button("取消", role: .cancel) {}
        }
        .alert(alertTitle, isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .onAppear {
            loadProgressivePreview()
            if insight == nil, let cached = photoService.aiMemory.insight(for: assetID) {
                self.insight = cached
                if customPrompt.isEmpty && !cached.editSuggestion.isEmpty {
                    customPrompt = cached.editSuggestion
                }
            }
        }
        .onDisappear {
            if requestID != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(requestID)
                requestID = PHInvalidImageRequestID
            }
            cleanupVideoPreview()
        }
    }

    private var previewHeader: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14)
                .fill(Color.secondary.opacity(0.12))
                .frame(height: 250)

            if let previewImage {
                Image(uiImage: previewImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 250)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            } else if isCloudOnly {
                VStack(spacing: 8) {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.largeTitle)
                    Text("原图在 iCloud，调用 AI 时将按需拉取")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
    }

    private var modelStatusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("当前绑定大模型", systemImage: "cpu")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button("修改配置") {
                    showConfigSheet = true
                }
                .font(.caption)
            }

            HStack(spacing: 12) {
                modelBadge(title: "理解", modelID: arkService.activeVisionModel)
                modelBadge(title: "生图", modelID: arkService.activeImageModel)
                modelBadge(title: "视频", modelID: arkService.activeVideoModel)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    private func modelBadge(title: String, modelID: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(modelID.isEmpty ? Color.orange : Color.green)
                .frame(width: 6, height: 6)
            Text(modelID.isEmpty ? "\(title): 未填" : "\(title): \(modelID)")
                .font(.caption2)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(modelID.isEmpty ? .orange : .secondary)
    }

    private var visionInsightSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("多模态视觉理解", systemImage: "eye")
                    .font(.headline)
                Spacer()
                Button {
                    isPromptFocused = false
                    runVisionAnalysis()
                } label: {
                    Label(insight == nil ? "开始理解" : "重新分析", systemImage: "sparkles")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
                .disabled(arkService.isProcessing)
            }

            if let insight {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Text(insight.latencyMs == 0
                             ? "已从本地 AI 记忆秒开 · 模型：\(insight.modelUsed)"
                             : "已调用模型：\(insight.modelUsed) · 耗时 \(String(format: "%.1f", Double(insight.latencyMs) / 1000.0))s")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    if !insight.sceneTags.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(insight.sceneTags, id: \.self) { tag in
                                    Text("# \(tag)")
                                        .font(.caption.weight(.medium))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }

                    Text(insight.description)
                        .font(.subheadline)

                    if !insight.socialCaption.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Text("“\(insight.socialCaption)”")
                                .font(.footnote.italic())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                UIPasteboard.general.string = insight.socialCaption
                                showAlert(title: "已复制配文", message: insight.socialCaption)
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.caption)
                            }
                        }
                        .padding(10)
                        .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if !insight.editSuggestion.isEmpty {
                        HStack {
                            Text("AI 建议：\(insight.editSuggestion)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("填入指令") {
                                customPrompt = insight.editSuggestion
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                }
                .padding(12)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            } else {
                Text("点击「开始理解」将调用你的理解模型分析画面，结果会自动存入本地 AI 记忆库。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemBackground).opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
    }

    private var creativeStudioSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("AI 修图与动态生成", systemImage: "wand.and.stars")
                .font(.headline)

            TextField("输入中文修图或视频动态指令...", text: $customPrompt, axis: .vertical)
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
                .focused($isPromptFocused)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(quickPrompts, id: \.self) { preset in
                        Button(preset) {
                            customPrompt = preset
                            isPromptFocused = false
                        }
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(.tertiarySystemBackground), in: Capsule())
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    isPromptFocused = false
                    runImageEditPreview()
                } label: {
                    Label("生成修图预览", systemImage: "photo.badge.plus")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .disabled(arkService.isProcessing || customPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    isPromptFocused = false
                    checkFaceAndStartVideo()
                } label: {
                    Label("生成视频预览", systemImage: "film.stack")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .disabled(arkService.isProcessing || customPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemBackground).opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
    }

    private func imagePreviewResultCard(_ preview: GeneratedImagePreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("AI 修图效果预览", systemImage: "photo.artframe")
                    .font(.headline)
                Spacer()
                Text("长按图片对比原图")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            ZStack(alignment: .topLeading) {
                let displayImg = (isComparingOriginal ? previewImage : preview.image) ?? preview.image
                Image(uiImage: displayImg)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .onLongPressGesture(minimumDuration: 0.1, pressing: { pressing in
                        isComparingOriginal = pressing
                    }, perform: {})

                Text(isComparingOriginal ? "原图" : "AI 效果图")
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(8)
            }

            Text("✓ 已由 \(preview.modelUsed) 生成 · 耗时 \(String(format: "%.1f", Double(preview.latencyMs) / 1000.0))s")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button {
                    saveEditedPreviewToPhone(preview)
                } label: {
                    Label(isImageSaved ? "已保存到 iPhone 相册" : "保存到 iPhone 相册",
                          systemImage: isImageSaved ? "checkmark.circle.fill" : "square.and.arrow.down")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(isImageSaved ? .green : .accentColor)
                .disabled(isImageSaved)

                Button(role: .destructive) {
                    editedPreview = nil
                    isImageSaved = false
                } label: {
                    Text("放弃")
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
            }

            // 支持直接用修图后的效果图（如日漫风格图）生成动态视频
            Button {
                runVideoFromEditedImage(preview.image)
            } label: {
                Label("用此修图效果直接生成动态视频", systemImage: "film.stack")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)
            .disabled(arkService.isProcessing)
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func videoPreviewResultCard(_ preview: GeneratedVideoPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("AI 视频效果预览", systemImage: "play.rectangle.fill")
                .font(.headline)

            if let videoPlayer {
                VideoPlayer(player: videoPlayer)
                    .frame(height: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("AI 视觉优化后的视频指令：")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(preview.optimizedPrompt)
                    .font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))

            Text("✓ 已由 \(preview.modelUsed) 生成 · 总耗时 \(String(format: "%.1f", Double(preview.latencyMs) / 1000.0))s")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button {
                    saveVideoPreviewToPhone(preview)
                } label: {
                    Label(isVideoSaved ? "已保存到 iPhone 相册" : "保存到 iPhone 相册",
                          systemImage: isVideoSaved ? "checkmark.circle.fill" : "square.and.arrow.down")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(isVideoSaved ? .green : .accentColor)
                .disabled(isVideoSaved)

                Button(role: .destructive) {
                    cleanupVideoPreview()
                } label: {
                    Text("放弃")
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func loadProgressivePreview() {
        guard previewImage == nil,
              let asset = photoService.asset(for: assetID) else {
            return
        }

        let options = PHImageRequestOptions()
        options.isSynchronous = false
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false

        requestID = PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: 1200, height: 1200),
            contentMode: .aspectFit,
            options: options
        ) { img, info in
            let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
            guard !isCancelled else { return }
            let inCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false

            Task { @MainActor in
                if let img {
                    self.previewImage = img
                } else if inCloud {
                    self.isCloudOnly = true
                }
            }
        }
    }

    private func runVisionAnalysis() {
        Task {
            do {
                let result = try await arkService.analyzeAsset(assetID: assetID)
                self.insight = result
                photoService.aiMemory.save(insight: result)
                if customPrompt.isEmpty && !result.editSuggestion.isEmpty {
                    customPrompt = result.editSuggestion
                }
            } catch {
                showAlert(title: "视觉理解失败", message: error.localizedDescription)
            }
        }
    }

    private func runImageEditPreview() {
        let prompt = customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        Task {
            do {
                let preview = try await arkService.generateEditedImage(assetID: assetID, prompt: prompt)
                self.editedPreview = preview
                self.isImageSaved = false
            } catch {
                showAlert(title: "AI 修图失败", message: error.localizedDescription)
            }
        }
    }

    private func saveEditedPreviewToPhone(_ preview: GeneratedImagePreview) {
        Task {
            do {
                try await arkService.saveImageToLibrary(preview.image)
                self.isImageSaved = true
                showAlert(title: "保存成功", message: "已将这张 AI 修图保存到你的 iPhone 相册。")
            } catch {
                showAlert(title: "保存失败", message: error.localizedDescription)
            }
        }
    }

    /// 本地离线检测是否含真人正脸，含人脸时先提醒并推荐先转动漫插画风格
    private func checkFaceAndStartVideo() {
        if let img = previewImage, ArkAIService.containsHumanFace(in: img) {
            showFaceWarningDialog = true
        } else {
            runVideoPreview()
        }
    }

    private func runVideoPreview() {
        let prompt = customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        Task {
            do {
                cleanupVideoPreview()
                let preview = try await arkService.generateVideoPreview(assetID: assetID, prompt: prompt)
                self.videoPreview = preview
                self.isVideoSaved = false
                let player = AVPlayer(url: preview.fileURL)
                self.videoPlayer = player
                player.play()
            } catch {
                showAlert(title: "图生视频失败", message: error.localizedDescription)
            }
        }
    }

    private func runVideoFromEditedImage(_ image: UIImage) {
        let prompt = "画面自然动起来，光影柔和流动，微风轻拂，镜头缓慢推进"
        Task {
            do {
                cleanupVideoPreview()
                let preview = try await arkService.generateVideoPreview(fromImage: image, prompt: prompt)
                self.videoPreview = preview
                self.isVideoSaved = false
                let player = AVPlayer(url: preview.fileURL)
                self.videoPlayer = player
                player.play()
            } catch {
                showAlert(title: "图生视频失败", message: error.localizedDescription)
            }
        }
    }

    private func saveVideoPreviewToPhone(_ preview: GeneratedVideoPreview) {
        Task {
            do {
                try await arkService.saveVideoToLibrary(at: preview.fileURL)
                self.isVideoSaved = true
                showAlert(title: "保存成功", message: "已将这段 AI 视频保存到你的 iPhone 相册。")
            } catch {
                showAlert(title: "保存失败", message: error.localizedDescription)
            }
        }
    }

    private func cleanupVideoPreview() {
        videoPlayer?.pause()
        videoPlayer = nil
        if let url = videoPreview?.fileURL {
            try? FileManager.default.removeItem(at: url)
        }
        videoPreview = nil
        isVideoSaved = false
    }

    private func showAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
    }
}

// MARK: - 真机端快速调整 API / 模型配置弹窗

private struct ArkConfigSheet: View {

    @Environment(\.dismiss) private var dismiss

    @AppStorage("ark_base_url") private var storedBaseURL: String = ""
    @AppStorage("ark_api_key") private var storedAPIKey: String = ""
    @AppStorage("ark_vision_model") private var storedVisionModel: String = ""
    @AppStorage("ark_image_model") private var storedImageModel: String = ""
    @AppStorage("ark_video_model") private var storedVideoModel: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("基础网关（留空则使用代码默认配置）") {
                    TextField("Base URL", text: $storedBaseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("API Key（覆盖默认值）", text: $storedAPIKey)
                }

                Section("模型接入点 ID（Endpoint / Model ID）") {
                    TextField("理解模型 ID（Vision LLM）", text: $storedVisionModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("生图模型 ID（Seedream）", text: $storedImageModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("生视频模型 ID（Seedance）", text: $storedVideoModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle("模型与网关配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
    }
}
