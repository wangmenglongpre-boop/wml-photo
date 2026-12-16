import Foundation
import SwiftUI
import Combine
import Photos
import AVFoundation
import Vision
import UIKit

// ============================================================================
// 模型与网关配置：个人 API Key 与模型 ID 仅在 App「模型配置」中填写，源码保持为空。
// ============================================================================
private enum ArkDefaultConfig {
    static let baseURL = "https://ark.cn-beijing.volces.com/api/v3"
    static let apiKey = ""
    static let visionModel = ""
    static let imageGenModel = ""
    static let videoGenModel = ""

    static let chatPath = "/chat/completions"
    static let imageGenPath = "/images/generations"
    static let videoTaskPath = "/contents/generations/tasks"
}

// MARK: - AI 结果与预览模型

struct ArkMediaInsight: Identifiable, Sendable {
    let id = UUID()
    let assetID: String
    let isVideo: Bool
    let sceneTags: [String]
    let description: String
    let socialCaption: String
    let editSuggestion: String
    let modelUsed: String
    let latencyMs: Int
}

struct GeneratedImagePreview: Identifiable, Sendable {
    let id = UUID()
    let image: UIImage
    let prompt: String
    let modelUsed: String
    let latencyMs: Int
}

struct GeneratedVideoPreview: Identifiable, Sendable {
    let id = UUID()
    let fileURL: URL
    let prompt: String
    let optimizedPrompt: String
    let modelUsed: String
    let latencyMs: Int
}

struct DailyMomentCuration: Identifiable, Sendable {
    let id = UUID()
    let title: String
    let story: String
    let tags: [String]
    let selectedAssetIDs: [String]
    let selectionReason: String
    let videoPrompt: String
    let heroAssetID: String
    let hasFaceFreeHero: Bool
    let modelUsed: String
    let latencyMs: Int
}

enum ArkServiceError: LocalizedError {
    case missingConfig(String)
    case mediaPreparationFailed
    case invalidResponse(String)
    case apiError(String)
    case taskTimeout

    var errorDescription: String? {
        switch self {
        case .missingConfig(let item):
            return "请先配置：\(item)（可点击右上角「模型配置」填写）"
        case .mediaPreparationFailed:
            return "无法读取该照片/视频（请检查网络或 iCloud 状态）"
        case .invalidResponse(let detail):
            return "模型返回格式解析失败：\(detail)"
        case .apiError(let msg):
            return "接口报错：\(msg)"
        case .taskTimeout:
            return "视频生成超时（超过 120 秒），请稍后重试"
        }
    }
}

// MARK: - 火山方舟 / 多模态 AI 客户端引擎

@MainActor
final class ArkAIService: ObservableObject {

    @AppStorage("ark_base_url") private var storedBaseURL: String = ""
    @AppStorage("ark_api_key") private var storedAPIKey: String = ""
    @AppStorage("ark_vision_model") private var storedVisionModel: String = ""
    @AppStorage("ark_image_model") private var storedImageModel: String = ""
    @AppStorage("ark_video_model") private var storedVideoModel: String = ""

    @Published private(set) var isProcessing = false
    @Published private(set) var statusHint: String = ""
    @Published private(set) var latestInsight: ArkMediaInsight?

    var activeBaseURL: String { resolved(storedBaseURL, fallback: ArkDefaultConfig.baseURL) }
    var activeAPIKey: String { resolved(storedAPIKey, fallback: ArkDefaultConfig.apiKey) }
    var activeVisionModel: String { resolved(storedVisionModel, fallback: ArkDefaultConfig.visionModel) }
    var activeImageModel: String { resolved(storedImageModel, fallback: ArkDefaultConfig.imageGenModel) }
    var activeVideoModel: String { resolved(storedVideoModel, fallback: ArkDefaultConfig.videoGenModel) }

    var isVisionReady: Bool { !activeAPIKey.isEmpty && !activeVisionModel.isEmpty }
    var isImageGenReady: Bool { !activeAPIKey.isEmpty && !activeImageModel.isEmpty }
    var isVideoGenReady: Bool { !activeAPIKey.isEmpty && !activeVideoModel.isEmpty }

    private func resolved(_ primary: String, fallback: String) -> String {
        let p = primary.trimmingCharacters(in: .whitespacesAndNewlines)
        return p.isEmpty ? fallback.trimmingCharacters(in: .whitespacesAndNewlines) : p
    }

    // MARK: - 能力 1：单张图片 / 视频多模态理解

    func analyzeAsset(assetID: String) async throws -> ArkMediaInsight {
        guard !activeAPIKey.isEmpty else { throw ArkServiceError.missingConfig("API Key") }
        guard !activeVisionModel.isEmpty else { throw ArkServiceError.missingConfig("理解模型 ID") }

        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil)
        guard let asset = fetchResult.firstObject else {
            throw ArkServiceError.mediaPreparationFailed
        }

        let isVideo = (asset.mediaType == .video)
        let modelID = activeVisionModel

        isProcessing = true
        statusHint = isVideo ? "正在本地抽取视频关键帧..." : "正在剥离 GPS/EXIF 元数据并压缩..."
        defer {
            isProcessing = false
            statusHint = ""
        }

        let jpegFrames: [Data]
        if isVideo {
            jpegFrames = await Self.extractVideoKeyFramesJPEG(for: assetID, frameCount: 4, maxDimension: 768)
        } else if let single = await Self.preparePrivacySafeJPEG(for: assetID, maxDimension: 1024) {
            jpegFrames = [single]
        } else {
            jpegFrames = []
        }

        guard !jpegFrames.isEmpty else {
            throw ArkServiceError.mediaPreparationFailed
        }

        statusHint = "正在调用理解模型（\(modelID)）..."
        let startTime = CFAbsoluteTimeGetCurrent()

        let prompt = isVideo
            ? """
              这是从一段手机视频中按时间顺序抽取的 \(jpegFrames.count) 帧关键画面。请分析这段视频，严格按以下纯 JSON 格式返回（不要输出 Markdown 代码块标记）：
              {
                "tags": ["场景标签1", "标签2", "标签3"],
                "description": "用1-2句话概括视频发生的内容、动作与氛围",
                "caption": "一句适合发朋友圈或短视频的配文",
                "edit_suggestion": "一句视频剪辑或封面优化建议"
              }
              """
            : """
              请分析这张照片，严格按以下纯 JSON 格式返回（不要输出 Markdown 代码块标记）：
              {
                "tags": ["标签1", "标签2", "标签3"],
                "description": "用1-2句话客观描述画面主体、光线与构图",
                "caption": "一句自然有质感的社交平台配文",
                "edit_suggestion": "一句可直接用于 AI 修图的简短指令（如：增强晚霞暖色调，提亮人物面部）"
              }
              """

        var contentItems: [[String: Any]] = [["type": "text", "text": prompt]]
        for data in jpegFrames {
            contentItems.append([
                "type": "image_url",
                "image_url": ["url": "data:image/jpeg;base64,\(data.base64EncodedString())"]
            ])
        }

        let body: [String: Any] = [
            "model": modelID,
            "messages": [["role": "user", "content": contentItems]],
            "temperature": 0.4
        ]

        let url = URL(string: activeBaseURL + ArkDefaultConfig.chatPath)!
        let responseData = try await Self.postJSON(url: url, apiKey: activeAPIKey, body: body, timeout: 45)
        let latencyMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)

        let insight = try Self.parseVisionResponse(
            data: responseData,
            assetID: assetID,
            isVideo: isVideo,
            modelUsed: modelID,
            latencyMs: latencyMs
        )
        self.latestInsight = insight
        return insight
    }

    // MARK: - 能力 2：AI 修图与海报风格化

    func generateEditedImage(assetID: String, prompt: String) async throws -> GeneratedImagePreview {
        guard !activeAPIKey.isEmpty else { throw ArkServiceError.missingConfig("API Key") }
        guard !activeImageModel.isEmpty else { throw ArkServiceError.missingConfig("生图模型 ID") }

        let modelID = activeImageModel
        isProcessing = true
        statusHint = "正在准备脱敏参考图..."
        defer {
            isProcessing = false
            statusHint = ""
        }

        guard let jpegData = await Self.preparePrivacySafeJPEG(for: assetID, maxDimension: 1024) else {
            throw ArkServiceError.mediaPreparationFailed
        }

        return try await runSeedreamGeneration(jpegData: jpegData, prompt: prompt, modelID: modelID)
    }

    func enhancePosterWithSeedream(posterImage: UIImage, stylePrompt: String) async throws -> GeneratedImagePreview {
        guard !activeAPIKey.isEmpty else { throw ArkServiceError.missingConfig("API Key") }
        guard !activeImageModel.isEmpty else { throw ArkServiceError.missingConfig("生图模型 ID") }

        let modelID = activeImageModel
        isProcessing = true
        statusHint = "正在准备海报底图..."
        defer {
            isProcessing = false
            statusHint = ""
        }

        guard let jpegData = Self.renderCleanJPEG(from: posterImage, maxDimension: 1280) else {
            throw ArkServiceError.mediaPreparationFailed
        }

        return try await runSeedreamGeneration(jpegData: jpegData, prompt: stylePrompt, modelID: modelID)
    }

    private func runSeedreamGeneration(jpegData: Data, prompt: String, modelID: String) async throws -> GeneratedImagePreview {
        statusHint = "正在调用生图模型（\(modelID)）..."
        let startTime = CFAbsoluteTimeGetCurrent()
        let dataURI = "data:image/jpeg;base64,\(jpegData.base64EncodedString())"

        let body: [String: Any] = [
            "model": modelID,
            "prompt": prompt,
            "image": dataURI,
            "response_format": "url",
            "watermark": false
        ]

        let url = URL(string: activeBaseURL + ArkDefaultConfig.imageGenPath)!
        let responseData = try await Self.postJSON(url: url, apiKey: activeAPIKey, body: body, timeout: 60)

        statusHint = "正在下载生成结果预览..."
        let generatedImage = try await Self.extractGeneratedImage(from: responseData)
        let latencyMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)

        return GeneratedImagePreview(
            image: generatedImage,
            prompt: prompt,
            modelUsed: modelID,
            latencyMs: latencyMs
        )
    }

    func saveImageToLibrary(_ image: UIImage) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAsset(from: image)
        }
    }

    // MARK: - 能力 3：单图生视频 & 端云混合导演剪辑（支持 Seedance 自动生成风格背景音）

    func generateVideoPreview(assetID: String, prompt: String) async throws -> GeneratedVideoPreview {
        guard !activeAPIKey.isEmpty else { throw ArkServiceError.missingConfig("API Key") }
        guard !activeVideoModel.isEmpty else { throw ArkServiceError.missingConfig("生视频模型 ID") }

        isProcessing = true
        statusHint = "正在准备首帧图像..."
        defer {
            isProcessing = false
            statusHint = ""
        }

        guard let jpegData = await Self.preparePrivacySafeThumbnailOrVideoFrame(for: assetID, maxDimension: 1024) else {
            throw ArkServiceError.mediaPreparationFailed
        }

        let preview = try await executeVideoGeneration(jpegData: jpegData, prompt: prompt)
        Self.configurePlaybackAudioSession()
        return preview
    }

    func generateVideoPreview(fromImage image: UIImage, prompt: String) async throws -> GeneratedVideoPreview {
        guard !activeAPIKey.isEmpty else { throw ArkServiceError.missingConfig("API Key") }
        guard !activeVideoModel.isEmpty else { throw ArkServiceError.missingConfig("生视频模型 ID") }

        isProcessing = true
        statusHint = "正在准备首帧图像..."
        defer {
            isProcessing = false
            statusHint = ""
        }

        guard let jpegData = Self.renderCleanJPEG(from: image, maxDimension: 1024) else {
            throw ArkServiceError.mediaPreparationFailed
        }

        let preview = try await executeVideoGeneration(jpegData: jpegData, prompt: prompt)
        Self.configurePlaybackAudioSession()
        return preview
    }

    /// 方案 2 + 1 完整联动（支持 Seedance 自动生成风格背景音并铺满整部混剪大片）
    func generateHybridMemoryVideo(
        curation: DailyMomentCuration,
        userVideoPrompt: String,
        title: String,
        dateText: String
    ) async throws -> GeneratedVideoPreview {
        guard !activeAPIKey.isEmpty else { throw ArkServiceError.missingConfig("API Key") }
        guard !activeVideoModel.isEmpty else { throw ArkServiceError.missingConfig("生视频模型 ID") }

        isProcessing = true
        statusHint = "正在提取开场首帧并执行本地人脸与人体安全检测..."
        defer {
            isProcessing = false
            statusHint = ""
        }

        let startTime = CFAbsoluteTimeGetCurrent()
        guard let rawHeroJPEG = await Self.preparePrivacySafeThumbnailOrVideoFrame(for: curation.heroAssetID, maxDimension: 1024) else {
            throw ArkServiceError.mediaPreparationFailed
        }

        var openingSeedJPEG = rawHeroJPEG
        var usedAnimeStylization = false

        // 1. 双重检测（正面人脸 + 侧脸/全身人体），命中即强制使用 Seedream 转为纯二次元手绘动画
        if Self.containsHumanFace(in: rawHeroJPEG) {
            guard !activeImageModel.isEmpty else {
                throw ArkServiceError.missingConfig("生图模型 ID（检测到人物首帧，需配置生图模型进行二次元转译）")
            }
            statusHint = "检测到人物画面，正在用 Seedream 转为二次元动画剧照..."
            let animePrompt = "宫崎骏吉卜力二维动画电影剧照，纯手绘赛璐璐动漫插画风格，二次元动漫角色造型，彻底去除真实照片与写实质感，色彩温暖明亮，保留场景氛围"
            let styledPreview = try await runSeedreamGeneration(
                jpegData: rawHeroJPEG,
                prompt: animePrompt,
                modelID: activeImageModel
            )
            if let styledJPEG = Self.renderCleanJPEG(from: styledPreview.image, maxDimension: 1024) {
                openingSeedJPEG = styledJPEG
                usedAnimeStylization = true
            }
        }

        // 2. 调用 Seedance 生成 5 秒有声动态开场（自动生成风格背景音）；若云端风控拦截，降级为纯本地运镜混剪
        var seedanceClipURL: URL?
        var seedancePromptSummary = ""
        var usedModelSummary = activeVideoModel

        do {
            let seedanceClip = try await executeVideoGeneration(jpegData: openingSeedJPEG, prompt: userVideoPrompt)
            seedanceClipURL = seedanceClip.fileURL
            seedancePromptSummary = seedanceClip.optimizedPrompt
            usedModelSummary = usedAnimeStylization ? "\(activeImageModel) + \(activeVideoModel)" : activeVideoModel
        } catch {
            statusHint = "云端动态片头触发风控限制，已自动切换为纯本地 1080P 电影运镜混剪..."
            usedModelSummary = "Apple AVFoundation 本地导演引擎"
        }

        defer {
            if let url = seedanceClipURL {
                try? FileManager.default.removeItem(at: url)
            }
        }

        // 3. 调用本地 AVFoundation 混剪器，提取 AI 背景音无缝循环铺满整部 1080P 大片
        statusHint = "正在本地导演混剪（提取 AI 背景音铺底 + 1080P 大片合成）..."
        let finalMovieURL = try await LocalMovieComposer.composeHybridMemoryMovie(
            aiOpeningVideoURL: seedanceClipURL,
            selectedAssetIDs: curation.selectedAssetIDs,
            title: title,
            dateText: dateText
        ) { progressText in
            Task { @MainActor in
                self.statusHint = progressText
            }
        }

        let hasBGM = await LocalMovieComposer.hasAudioTrack(url: finalMovieURL)
        let pipelineNote: String
        if let _ = seedanceClipURL {
            let audioTag = hasBGM ? "已生成 AI 风格配乐并铺满全片" : "当前视频模型未输出音轨，建议配置 Seedance 1.5 Pro / 2.0 开启自动配乐"
            let prefix = usedAnimeStylization ? "二次元动态开场 + 本地真实图影混剪" : "Seedance 动态开场 + 本地真实图影混剪"
            pipelineNote = "【\(prefix) · \(audioTag)】\(seedancePromptSummary)"
        } else {
            pipelineNote = "【已触发云端真人隐私保护，自动采用本地 1080P 高清原图缓慢推拉运镜混剪大片】"
        }

        Self.configurePlaybackAudioSession()
        let latencyMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)
        return GeneratedVideoPreview(
            fileURL: finalMovieURL,
            prompt: userVideoPrompt,
            optimizedPrompt: pipelineNote,
            modelUsed: usedModelSummary,
            latencyMs: latencyMs
        )
    }

    private func executeVideoGeneration(jpegData: Data, prompt: String) async throws -> GeneratedVideoPreview {
        let videoModelID = activeVideoModel
        let startTime = CFAbsoluteTimeGetCurrent()

        var finalPrompt = prompt
        if isVisionReady {
            statusHint = "正在调用视觉大模型分析画面并生成视频与配乐指令..."
            do {
                finalPrompt = try await optimizeVideoPrompt(jpegData: jpegData, userPrompt: prompt)
            } catch {
                throw ArkServiceError.apiError("提示词自动优化阶段失败：\(error.localizedDescription)")
            }
        }

        statusHint = "指令已优化，正在提交视频任务（\(videoModelID)）..."
        let dataURI = "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
        let createURL = URL(string: activeBaseURL + ArkDefaultConfig.videoTaskPath)!

        let baseContent: [[String: Any]] = [
            ["type": "text", "text": finalPrompt],
            ["type": "image_url", "image_url": ["url": dataURI]]
        ]

        // 优先开启 generate_audio: true（Seedance 1.5 Pro / 2.0 / 2.5 支持音画同出）；若老模型不支持则自动回退
        let audioBody: [String: Any] = [
            "model": videoModelID,
            "content": baseContent,
            "generate_audio": true
        ]

        let createData: Data
        do {
            createData = try await Self.postJSON(url: createURL, apiKey: activeAPIKey, body: audioBody, timeout: 30)
        } catch {
            let errText = error.localizedDescription.lowercased()
            if errText.contains("generate_audio") || errText.contains("invalidparameter") || errText.contains("unsupported") {
                let fallbackBody: [String: Any] = [
                    "model": videoModelID,
                    "content": baseContent
                ]
                createData = try await Self.postJSON(url: createURL, apiKey: activeAPIKey, body: fallbackBody, timeout: 30)
            } else {
                throw error
            }
        }

        guard let root = try JSONSerialization.jsonObject(with: createData) as? [String: Any],
              let taskID = root["id"] as? String else {
            throw ArkServiceError.invalidResponse("未获取到视频任务 task_id")
        }

        let queryURL = URL(string: "\(activeBaseURL)\(ArkDefaultConfig.videoTaskPath)/\(taskID)")!
        var videoURLString: String?

        for attempt in 1...40 {
            try await Task.sleep(for: .seconds(3))
            statusHint = "Seedance 音画渲染中（已等待 \(attempt * 3)s）..."

            let statusData = try await Self.getJSON(url: queryURL, apiKey: activeAPIKey)
            guard let statusRoot = try JSONSerialization.jsonObject(with: statusData) as? [String: Any],
                  let status = statusRoot["status"] as? String else {
                continue
            }

            if status == "succeeded" || status == "completed" {
                if let content = statusRoot["content"] as? [String: Any],
                   let urlStr = content["video_url"] as? String {
                    videoURLString = urlStr
                } else if let output = statusRoot["output"] as? [String: Any],
                          let urlStr = output["video_url"] as? String {
                    videoURLString = urlStr
                }
                break
            } else if status == "failed" || status == "canceled" {
                if let errDict = statusRoot["error"] as? [String: Any] {
                    let code = errDict["code"] as? String ?? ""
                    let msg = errDict["message"] as? String ?? "\(errDict)"
                    throw ArkServiceError.apiError(code.isEmpty ? msg : "[\(code)] \(msg)")
                }
                throw ArkServiceError.apiError("任务状态：\(status)")
            }
        }

        guard let finalVideoURLStr = videoURLString,
              let finalVideoURL = URL(string: finalVideoURLStr) else {
            throw ArkServiceError.taskTimeout
        }

        statusHint = "正在下载 Seedance 有声动态片段..."
        let (mp4Data, _) = try await URLSession.shared.data(from: finalVideoURL)
        let tempFileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("wml_seedance_\(UUID().uuidString).mp4")
        try mp4Data.write(to: tempFileURL)

        let latencyMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)
        return GeneratedVideoPreview(
            fileURL: tempFileURL,
            prompt: prompt,
            optimizedPrompt: finalPrompt,
            modelUsed: videoModelID,
            latencyMs: latencyMs
        )
    }

    private func optimizeVideoPrompt(jpegData: Data, userPrompt: String) async throws -> String {
        let visionModelID = activeVisionModel
        let dataURI = "data:image/jpeg;base64,\(jpegData.base64EncodedString())"

        let systemGuide = """
        你是一个专业的 AI 音画同出视频导演与提示词专家。请仔细观察这张首帧图片，结合用户的原始想法，改写为一条高质量中文音画动态描述（50～95字）。
        规则：
        1. 严格基于画面中真实存在的主体、画风与环境，包含自然微动、光影变化与平滑镜头推进。
        2. 必须根据画面风格与情绪，在末尾明确描述匹配的纯音乐背景乐（BGM）与细腻环境音效（例如：二次元治愈画面配以温暖轻柔的钢琴与八音盒旋律及微风声；户外风景配以清新原声吉他轻音乐与自然风声）。
        3. 避免剧烈形变与违规词，直接输出纯文本提示词本身，不含引号或前缀。
        用户原始想法：\(userPrompt)
        """

        let body: [String: Any] = [
            "model": visionModelID,
            "messages": [[
                "role": "user",
                "content": [
                    ["type": "text", "text": systemGuide],
                    ["type": "image_url", "image_url": ["url": dataURI]]
                ]
            ]],
            "temperature": 0.3
        ]

        let url = URL(string: activeBaseURL + ArkDefaultConfig.chatPath)!
        let data = try await Self.postJSON(url: url, apiKey: activeAPIKey, body: body, timeout: 25)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw ArkServiceError.invalidResponse("视觉模型未返回优化后的提示词")
        }

        let cleaned = content
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'“”")))
        return cleaned.isEmpty ? userPrompt : cleaned
    }

    private nonisolated static func configurePlaybackAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
    }

    func saveVideoToLibrary(at fileURL: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
        }
    }

    // MARK: - 能力 4：多图联合理解与故事创作

    func summarizeMultipleAssets(assetIDs: [String], userPrompt: String) async throws -> String {
        guard !activeAPIKey.isEmpty else { throw ArkServiceError.missingConfig("API Key") }
        guard !activeVisionModel.isEmpty else { throw ArkServiceError.missingConfig("理解模型 ID") }

        let targetIDs = Array(assetIDs.prefix(4))
        guard !targetIDs.isEmpty else { throw ArkServiceError.mediaPreparationFailed }

        isProcessing = true
        statusHint = "正在本地脱敏并压缩 \(targetIDs.count) 项素材..."
        defer {
            isProcessing = false
            statusHint = ""
        }

        var contentItems: [[String: Any]] = [["type": "text", "text": userPrompt]]
        for id in targetIDs {
            if let jpeg = await Self.preparePrivacySafeThumbnailOrVideoFrame(for: id, maxDimension: 768) {
                contentItems.append([
                    "type": "image_url",
                    "image_url": ["url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())"]
                ])
            }
        }

        guard contentItems.count > 1 else { throw ArkServiceError.mediaPreparationFailed }

        statusHint = "正在请求 AI 撰写图文内容..."
        let body: [String: Any] = [
            "model": activeVisionModel,
            "messages": [["role": "user", "content": contentItems]],
            "temperature": 0.6
        ]

        let url = URL(string: activeBaseURL + ArkDefaultConfig.chatPath)!
        let data = try await Self.postJSON(url: url, apiKey: activeAPIKey, body: body, timeout: 45)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let reply = message["content"] as? String else {
            throw ArkServiceError.invalidResponse("未获取到多图创作文本")
        }

        return reply.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 能力 5：纯文本搜索意图解析

    func parseSearchIntent(query: String) async throws -> SearchQueryIntent {
        guard !activeAPIKey.isEmpty else { throw ArkServiceError.missingConfig("API Key") }
        guard !activeVisionModel.isEmpty else { throw ArkServiceError.missingConfig("理解模型 ID") }

        let modelID = activeVisionModel
        let todayStr = Self.isoDateString(from: Date())
        let startTime = CFAbsoluteTimeGetCurrent()

        let prompt = """
        你是一个本地手机相册检索引擎的查询解析器。今天日期是 \(todayStr)。
        请将用户的中文口语搜图需求解析为结构化检索条件，严格按以下纯 JSON 格式返回（不要输出任何 Markdown 标记）：
        {
          "start_date": "YYYY-MM-DD 或 null",
          "end_date": "YYYY-MM-DD 或 null",
          "is_screenshot": true 或 false 或 null,
          "is_favorite": true 或 false 或 null,
          "has_location": true 或 false 或 null,
          "zh_keywords": ["从口语中提炼3到8个中文核心词及同义词，用于在本地AI记忆库检索中文描述与标签"],
          "vision_tags": ["8到15个匹配的英文通用场景物体词，用于匹配 Apple Vision 标签"],
          "ocr_keywords": ["如果找截图/票据里的特定文字提取1到4个关键词，否则空数组"],
          "intent_summary": "用简短中文概括解析出的搜索条件"
        }

        用户搜索词：\(query)
        """

        let body: [String: Any] = [
            "model": modelID,
            "messages": [["role": "user", "content": prompt]],
            "temperature": 0.1
        ]

        let url = URL(string: activeBaseURL + ArkDefaultConfig.chatPath)!
        let data = try await Self.postJSON(url: url, apiKey: activeAPIKey, body: body, timeout: 20)
        let latencyMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)

        return try Self.parseIntentJSON(data: data, rawQuery: query, modelUsed: modelID, latencyMs: latencyMs)
    }

    // MARK: - 能力 6：当日图影 AI 理解与智能挑片

    func curateDailyMoment(assetIDs: [String], dateString: String) async throws -> DailyMomentCuration {
        guard !activeAPIKey.isEmpty else { throw ArkServiceError.missingConfig("API Key") }
        guard !activeVisionModel.isEmpty else { throw ArkServiceError.missingConfig("理解模型 ID") }

        let candidates = Array(assetIDs.prefix(8))
        guard !candidates.isEmpty else { throw ArkServiceError.mediaPreparationFailed }

        let modelID = activeVisionModel
        isProcessing = true
        statusHint = "正在本地脱敏提取并执行离线人脸与人体安全检测..."
        defer {
            isProcessing = false
            statusHint = ""
        }

        let startTime = CFAbsoluteTimeGetCurrent()
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: candidates, options: nil)
        var assetMap: [String: PHAsset] = [:]
        fetchResult.enumerateObjects { asset, _, _ in
            assetMap[asset.localIdentifier] = asset
        }

        var validCandidates: [(index: Int, assetID: String, isVideo: Bool, durationSec: Int, hasFace: Bool, jpeg: Data)] = []

        for id in candidates {
            guard let asset = assetMap[id],
                  let jpeg = await Self.preparePrivacySafeThumbnailOrVideoFrame(for: id, maxDimension: 512) else {
                continue
            }
            let isVideo = (asset.mediaType == .video)
            let dur = isVideo ? Int(round(asset.duration)) : 0
            let hasFace = Self.containsHumanFace(in: jpeg)
            validCandidates.append((validCandidates.count, id, isVideo, dur, hasFace, jpeg))
        }

        guard !validCandidates.isEmpty else { throw ArkServiceError.mediaPreparationFailed }

        statusHint = "正在调用视觉大模型分析并挑选当日精彩瞬间..."

        var manifestLines: [String] = []
        for item in validCandidates {
            let typeText = item.isVideo ? "视频关键帧（时长 \(item.durationSec) 秒）" : "照片"
            let faceNote = item.hasFace ? "【含人物】" : "【无人物】"
            manifestLines.append("编号 [\(item.index)]：\(typeText) \(faceNote)")
        }

        let prompt = """
        这是我在 \(dateString) 拍摄的 \(validCandidates.count) 项素材，编号如下：
        \(manifestLines.joined(separator: "\n"))

        请作为相册策展人严格按纯 JSON 返回（不要输出 Markdown 代码块标记）：
        1. 挑出 2 到 4 项最有故事感、画面清晰的素材编号（人像合影和精彩短视频优先保留），剔除模糊废片。
        2. 拟定标题、60～100字当日回忆录、2～3个标签，以及一段适合作为片头动态视频与背景音乐风格的描述（50字以内）。
        {
          "title": "4到10字标题",
          "selected_indices": [0, 2],
          "selection_reason": "挑片理由",
          "story": "回忆录正文",
          "tags": ["标签1", "标签2"],
          "video_prompt": "片头动态画面与匹配背景音乐描述"
        }
        """

        var contentItems: [[String: Any]] = [["type": "text", "text": prompt]]
        for item in validCandidates {
            contentItems.append([
                "type": "image_url",
                "image_url": ["url": "data:image/jpeg;base64,\(item.jpeg.base64EncodedString())"]
            ])
        }

        let body: [String: Any] = [
            "model": modelID,
            "messages": [["role": "user", "content": contentItems]],
            "temperature": 0.4
        ]

        let url = URL(string: activeBaseURL + ArkDefaultConfig.chatPath)!
        let responseData = try await Self.postJSON(url: url, apiKey: activeAPIKey, body: body, timeout: 50)
        let latencyMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)

        return try Self.parseDailyCurationResponse(
            data: responseData,
            candidates: validCandidates.map { ($0.assetID, $0.isVideo, $0.hasFace) },
            dateString: dateString,
            modelUsed: modelID,
            latencyMs: latencyMs
        )
    }

    // MARK: - 本地离线人脸 + 人体双重检测

    nonisolated static func containsHumanFace(in jpegData: Data) -> Bool {
        guard let uiImage = UIImage(data: jpegData), let cgImage = uiImage.cgImage else { return false }
        return containsHumanFace(in: cgImage)
    }

    nonisolated static func containsHumanFace(in image: UIImage) -> Bool {
        if let cgImage = image.cgImage { return containsHumanFace(in: cgImage) }
        guard let jpeg = image.jpegData(compressionQuality: 0.7),
              let uiImg = UIImage(data: jpeg),
              let cgImg = uiImg.cgImage else { return false }
        return containsHumanFace(in: cgImg)
    }

    private nonisolated static func containsHumanFace(in cgImage: CGImage) -> Bool {
        let faceRequest = VNDetectFaceRectanglesRequest()
        let humanRequest = VNDetectHumanRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([faceRequest, humanRequest])) != nil else { return false }
        let hasFace = !(faceRequest.results?.isEmpty ?? true)
        let hasHuman = !(humanRequest.results?.isEmpty ?? true)
        return hasFace || hasHuman
    }

    // MARK: - 底层解析与网络工具

    private nonisolated static func isoDateString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }

    private nonisolated static func parseIntentJSON(
        data: Data,
        rawQuery: String,
        modelUsed: String,
        latencyMs: Int
    ) throws -> SearchQueryIntent {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              var content = message["content"] as? String else {
            throw ArkServiceError.invalidResponse("意图解析返回缺少 content")
        }

        let fence = String(repeating: "`", count: 3)
        content = content
            .replacingOccurrences(of: "\(fence)json", with: "")
            .replacingOccurrences(of: fence, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let jsonData = content.data(using: .utf8),
              let parsed = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw ArkServiceError.invalidResponse("意图解析 JSON 格式异常")
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")

        var startDate: Date?
        if let s = parsed["start_date"] as? String, let d = formatter.date(from: s) {
            startDate = Calendar.current.startOfDay(for: d)
        }
        var endDate: Date?
        if let e = parsed["end_date"] as? String, let d = formatter.date(from: e) {
            endDate = Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: d)
        }

        let zhKeys = (parsed["zh_keywords"] as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let cleanTags = (parsed["vision_tags"] as? [String] ?? [])
            .map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let ocrKeys = parsed["ocr_keywords"] as? [String] ?? []
        let summary = parsed["intent_summary"] as? String ?? rawQuery

        return SearchQueryIntent(
            startDate: startDate,
            endDate: endDate,
            isScreenshot: parsed["is_screenshot"] as? Bool,
            isFavorite: parsed["is_favorite"] as? Bool,
            hasLocation: parsed["has_location"] as? Bool,
            zhKeywords: zhKeys,
            visionTags: cleanTags,
            ocrKeywords: ocrKeys,
            intentSummary: summary,
            usedLLM: true,
            modelUsed: modelUsed,
            latencyMs: latencyMs
        )
    }

    private nonisolated static func parseDailyCurationResponse(
        data: Data,
        candidates: [(assetID: String, isVideo: Bool, hasFace: Bool)],
        dateString: String,
        modelUsed: String,
        latencyMs: Int
    ) throws -> DailyMomentCuration {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              var content = message["content"] as? String else {
            throw ArkServiceError.invalidResponse("当日策展返回缺少 content")
        }

        let fence = String(repeating: "`", count: 3)
        content = content
            .replacingOccurrences(of: "\(fence)json", with: "")
            .replacingOccurrences(of: fence, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        func selectBestHero(preferredIDs: [String]) -> (id: String, isFaceFree: Bool) {
            let metaMap = Dictionary(uniqueKeysWithValues: candidates.map { ($0.assetID, ($0.isVideo, $0.hasFace)) })
            if let pickedPhoto = preferredIDs.first(where: { metaMap[$0]?.0 == false && metaMap[$0]?.1 == false }) {
                return (pickedPhoto, true)
            }
            if let pickedAny = preferredIDs.first(where: { metaMap[$0]?.1 == false }) {
                return (pickedAny, true)
            }
            if let dayPhoto = candidates.first(where: { !$0.isVideo && !$0.hasFace })?.assetID {
                return (dayPhoto, true)
            }
            if let dayAny = candidates.first(where: { !$0.hasFace })?.assetID {
                return (dayAny, true)
            }
            return (preferredIDs.first ?? candidates.first?.assetID ?? "", false)
        }

        guard let jsonData = content.data(using: .utf8),
              let parsed = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            let fallbackIDs = Array(candidates.prefix(4).map(\.assetID))
            let hero = selectBestHero(preferredIDs: fallbackIDs)
            return DailyMomentCuration(
                title: "\(dateString) 时光片段",
                story: content,
                tags: ["时光回忆"],
                selectedAssetIDs: fallbackIDs,
                selectionReason: "已自动选取当日代表画面",
                videoPrompt: "画面光线柔和流动，微风轻拂，配以温暖治愈的钢琴轻音乐",
                heroAssetID: hero.id,
                hasFaceFreeHero: hero.isFaceFree,
                modelUsed: modelUsed,
                latencyMs: latencyMs
            )
        }

        let rawIndices = parsed["selected_indices"] as? [Int] ?? []
        var pickedIDs: [String] = []
        var seen = Set<Int>()
        for idx in rawIndices where idx >= 0 && idx < candidates.count && seen.insert(idx).inserted {
            pickedIDs.append(candidates[idx].assetID)
        }
        if pickedIDs.isEmpty {
            pickedIDs = Array(candidates.prefix(4).map(\.assetID))
        } else {
            pickedIDs = Array(pickedIDs.prefix(4))
        }

        let hero = selectBestHero(preferredIDs: pickedIDs)

        return DailyMomentCuration(
            title: (parsed["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? (parsed["title"] as! String)
                : "\(dateString) 时光记忆",
            story: parsed["story"] as? String ?? "记录值得珍藏的一天。",
            tags: parsed["tags"] as? [String] ?? ["时光回忆"],
            selectedAssetIDs: pickedIDs,
            selectionReason: parsed["selection_reason"] as? String ?? "AI 综合构图与故事性精选",
            videoPrompt: parsed["video_prompt"] as? String ?? "画面光影缓慢流动，自然微动，配以温暖治愈的钢琴轻音乐",
            heroAssetID: hero.id,
            hasFaceFreeHero: hero.isFaceFree,
            modelUsed: modelUsed,
            latencyMs: latencyMs
        )
    }

    private nonisolated static func postJSON(url: URL, apiKey: String, body: [String: Any], timeout: TimeInterval) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ArkServiceError.invalidResponse("无 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw ArkServiceError.apiError(msg)
        }
        return data
    }

    private nonisolated static func getJSON(url: URL, apiKey: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ArkServiceError.invalidResponse("轮询任务状态失败")
        }
        return data
    }

    nonisolated static func preparePrivacySafeThumbnailOrVideoFrame(for assetID: String, maxDimension: CGFloat) async -> Data? {
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil)
        guard let asset = fetchResult.firstObject else { return nil }
        if asset.mediaType == .video {
            return (await extractVideoKeyFramesJPEG(for: assetID, frameCount: 1, maxDimension: maxDimension)).first
        } else {
            return await preparePrivacySafeJPEG(for: assetID, maxDimension: maxDimension)
        }
    }

    private nonisolated static func preparePrivacySafeJPEG(for assetID: String, maxDimension: CGFloat) async -> Data? {
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil)
        guard let asset = fetchResult.firstObject else { return nil }

        return await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isSynchronous = false
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .exact
            options.isNetworkAccessAllowed = true

            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: maxDimension, height: maxDimension),
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if isDegraded { return }
                guard let image else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: renderCleanJPEG(from: image, maxDimension: maxDimension))
            }
        }
    }

    private nonisolated static func extractVideoKeyFramesJPEG(for assetID: String, frameCount: Int, maxDimension: CGFloat) async -> [Data] {
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil)
        guard let phAsset = fetchResult.firstObject else { return [] }

        let avAsset: AVAsset? = await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.deliveryMode = .mediumQualityFormat
            options.isNetworkAccessAllowed = true
            PHImageManager.default().requestAVAsset(forVideo: phAsset, options: options) { asset, _, _ in
                continuation.resume(returning: asset)
            }
        }

        guard let avAsset, let duration = try? await avAsset.load(.duration) else { return [] }
        let totalSeconds = CMTimeGetSeconds(duration)
        guard totalSeconds > 0 else { return [] }

        let generator = AVAssetImageGenerator(asset: avAsset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxDimension, height: maxDimension)

        var frames: [Data] = []
        let step = totalSeconds / Double(frameCount + 1)
        for i in 1...frameCount {
            let time = CMTime(seconds: step * Double(i), preferredTimescale: 600)
            if let (cgImage, _) = try? await generator.image(at: time) {
                if let jpeg = renderCleanJPEG(from: UIImage(cgImage: cgImage), maxDimension: maxDimension) {
                    frames.append(jpeg)
                }
            }
        }
        return frames
    }

    private nonisolated static func renderCleanJPEG(from image: UIImage, maxDimension: CGFloat) -> Data? {
        let maxSide = max(image.size.width, image.size.height)
        guard maxSide > 0 else { return nil }
        let scale = min(1.0, maxDimension / maxSide)
        let newSize = CGSize(width: floor(image.size.width * scale), height: floor(image.size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        let cleanImage = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
        return cleanImage.jpegData(compressionQuality: 0.85)
    }

    private nonisolated static func parseVisionResponse(
        data: Data,
        assetID: String,
        isVideo: Bool,
        modelUsed: String,
        latencyMs: Int
    ) throws -> ArkMediaInsight {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              var content = message["content"] as? String else {
            throw ArkServiceError.invalidResponse("缺少 choices[0].message.content")
        }

        let fence = String(repeating: "`", count: 3)
        content = content
            .replacingOccurrences(of: "\(fence)json", with: "")
            .replacingOccurrences(of: fence, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let jsonData = content.data(using: .utf8),
              let parsed = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return ArkMediaInsight(
                assetID: assetID,
                isVideo: isVideo,
                sceneTags: [isVideo ? "AI 视频分析" : "AI 视觉分析"],
                description: content,
                socialCaption: "",
                editSuggestion: "",
                modelUsed: modelUsed,
                latencyMs: latencyMs
            )
        }

        return ArkMediaInsight(
            assetID: assetID,
            isVideo: isVideo,
            sceneTags: parsed["tags"] as? [String] ?? [],
            description: parsed["description"] as? String ?? "分析完成",
            socialCaption: parsed["caption"] as? String ?? "",
            editSuggestion: parsed["edit_suggestion"] as? String ?? "",
            modelUsed: modelUsed,
            latencyMs: latencyMs
        )
    }

    private nonisolated static func extractGeneratedImage(from data: Data) async throws -> UIImage {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataArray = root["data"] as? [[String: Any]],
              let first = dataArray.first else {
            throw ArkServiceError.invalidResponse("缺少 data[0] 图片结果")
        }

        if let b64 = first["b64_json"] as? String,
           let imgData = Data(base64Encoded: b64),
           let image = UIImage(data: imgData) {
            return image
        }

        if let urlStr = first["url"] as? String,
           let imgURL = URL(string: urlStr) {
            let (imgData, _) = try await URLSession.shared.data(from: imgURL)
            if let image = UIImage(data: imgData) {
                return image
            }
        }

        throw ArkServiceError.invalidResponse("无法解码返回的图片数据")
    }
}
