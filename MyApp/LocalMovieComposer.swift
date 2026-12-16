import Foundation
import SwiftUI
import AVFoundation
import CoreImage
import Photos
import UIKit

// MARK: - 本地离线 1080P 混合导演剪辑引擎（Seedance 音画开场 + 真实图影 Ken Burns 混剪 + AI 配乐全片铺底）

enum LocalMovieComposer {

    enum ComposerError: LocalizedError {
        case writerSetupFailed
        case noMediaFramesRendered

        var errorDescription: String? {
            switch self {
            case .writerSetupFailed:
                return "本地视频编码器初始化失败"
            case .noMediaFramesRendered:
                return "未能提取到可用于合成的视频或图片画面"
            }
        }
    }

    private enum PreparedClip: @unchecked Sendable {
        case photo(UIImage)
        case video(AVAsset)
    }

    nonisolated private static let outputSize = CGSize(width: 1080, height: 1440)
    nonisolated private static let fps: Int32 = 30
    nonisolated private static let audioSampleRate: Double = 44_100
    nonisolated private static let audioChannels: Int = 2

    /// 检查视频文件是否包含可用音轨
    nonisolated static func hasAudioTrack(url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        let tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        return !tracks.isEmpty
    }

    /// 将 Seedance 生成的 AI 有声动态开场 + 当天精选的真实照片与实拍视频混剪为完整 1080P MP4，并将 AI 背景音无缝铺满全片
    nonisolated static func composeHybridMemoryMovie(
        aiOpeningVideoURL: URL?,
        selectedAssetIDs: [String],
        title: String,
        dateText: String,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> URL {
        let titleOverlay = await MainActor.run {
            renderTitleOverlayImage(title: title, dateText: dateText, canvasSize: outputSize)
        }

        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: selectedAssetIDs, options: nil)
        var assetMap: [String: PHAsset] = [:]
        fetchResult.enumerateObjects { asset, _, _ in
            assetMap[asset.localIdentifier] = asset
        }

        var clips: [PreparedClip] = []
        for id in selectedAssetIDs {
            guard let asset = assetMap[id] else { continue }
            if asset.mediaType == .video {
                if let avAsset = await fetchAVAsset(for: asset) {
                    clips.append(.video(avAsset))
                }
            } else {
                if let img = await fetchHighResUIImage(for: asset, maxDimension: 1440) {
                    clips.append(.photo(img))
                }
            }
        }

        // 预先提取 Seedance 动态开场里的 AI 背景音乐 PCM 采样
        var extractedBGM: [Int16] = []
        if let aiURL = aiOpeningVideoURL {
            extractedBGM = await extractPCMFromVideo(url: aiURL)
        }
        let bgmSnapshot = extractedBGM

        return try await Task.detached(priority: .userInitiated) {
            let outputURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("wml_director_cut_\(UUID().uuidString).mp4")
            try? FileManager.default.removeItem(at: outputURL)

            guard let writer = try? AVAssetWriter(outputURL: outputURL, fileType: .mp4) else {
                throw ComposerError.writerSetupFailed
            }

            // 1. 配置 1080P H.264 视频轨
            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(outputSize.width),
                AVVideoHeightKey: Int(outputSize.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 6_500_000,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                ]
            ]

            let videoWriterInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            videoWriterInput.expectsMediaDataInRealTime = false

            let adaptorAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: Int(outputSize.width),
                kCVPixelBufferHeightKey as String: Int(outputSize.height)
            ]
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: videoWriterInput,
                sourcePixelBufferAttributes: adaptorAttrs
            )

            guard writer.canAdd(videoWriterInput) else {
                throw ComposerError.writerSetupFailed
            }
            writer.add(videoWriterInput)

            // 2. 若提取到了 Seedance 背景音，配置 AAC 立体声音轨
            var audioWriterInput: AVAssetWriterInput?
            if !bgmSnapshot.isEmpty {
                let audioSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: audioSampleRate,
                    AVNumberOfChannelsKey: audioChannels,
                    AVEncoderBitRateKey: 128_000
                ]
                let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                aInput.expectsMediaDataInRealTime = false
                if writer.canAdd(aInput) {
                    writer.add(aInput)
                    audioWriterInput = aInput
                }
            }

            guard writer.startWriting() else {
                throw ComposerError.writerSetupFailed
            }
            writer.startSession(atSourceTime: .zero)

            let ciContext = CIContext(options: [.useSoftwareRenderer: false])
            var currentFrameIndex: Int64 = 0

            // 阶段 A：写入 Seedance AI 动态开场片段（最多 5 秒，叠加手账标题卡）
            if let aiURL = aiOpeningVideoURL {
                onProgress("正在混剪 Seedance 动态开场与手账片头...")
                let aiAsset = AVURLAsset(url: aiURL)
                currentFrameIndex = await appendVideoAsset(
                    aiAsset,
                    maxSeconds: 5.0,
                    overlayImage: titleOverlay,
                    startFrameIndex: currentFrameIndex,
                    writerInput: videoWriterInput,
                    adaptor: adaptor,
                    ciContext: ciContext
                )
            }

            // 阶段 B：依次写入精选真实照片（Ken Burns 缓慢推拉运镜）与实拍短视频
            for (idx, clip) in clips.enumerated() {
                onProgress("正在本地合成第 \(idx + 1)/\(clips.count) 段真实回忆镜头...")
                switch clip {
                case .photo(let image):
                    currentFrameIndex = appendKenBurnsPhoto(
                        image,
                        durationSeconds: 3.0,
                        zoomIn: (idx % 2 == 0),
                        startFrameIndex: currentFrameIndex,
                        writerInput: videoWriterInput,
                        adaptor: adaptor,
                        ciContext: ciContext
                    )
                case .video(let avAsset):
                    currentFrameIndex = await appendVideoAsset(
                        avAsset,
                        maxSeconds: 4.0,
                        overlayImage: nil,
                        startFrameIndex: currentFrameIndex,
                        writerInput: videoWriterInput,
                        adaptor: adaptor,
                        ciContext: ciContext
                    )
                }
            }

            guard currentFrameIndex > 0 else {
                throw ComposerError.noMediaFramesRendered
            }

            videoWriterInput.markAsFinished()

            // 阶段 C：将 Seedance 风格背景音无缝循环、淡入淡出并写入全片音轨
            if let aInput = audioWriterInput {
                onProgress("正在将 AI 风格背景音无缝铺满整部大片...")
                let totalSeconds = Double(currentFrameIndex) / Double(fps)
                let loopedSamples = buildLoopedAudioSamples(source: bgmSnapshot, targetDurationSeconds: totalSeconds)
                appendAudioSamples(loopedSamples, to: aInput)
                aInput.markAsFinished()
            }

            await writer.finishWriting()

            if writer.status != .completed {
                throw writer.error ?? ComposerError.writerSetupFailed
            }

            return outputURL
        }.value
    }

    // MARK: - 音频提取、无缝交叉淡化循环与 AAC 写入

    private nonisolated static func extractPCMFromVideo(url: URL) async -> [Int16] {
        let asset = AVURLAsset(url: url)
        guard let audioTrack = (try? await asset.loadTracks(withMediaType: .audio))?.first,
              let reader = try? AVAssetReader(asset: asset) else {
            return []
        }

        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: audioSampleRate,
            AVNumberOfChannelsKey: audioChannels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        let trackOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: outputSettings)
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else { return [] }
        reader.add(trackOutput)
        guard reader.startReading() else { return [] }

        var samples: [Int16] = []
        while reader.status == .reading, let sampleBuffer = trackOutput.copyNextSampleBuffer() {
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let byteLength = CMBlockBufferGetDataLength(blockBuffer)
            guard byteLength >= 2 else { continue }

            let count = byteLength / MemoryLayout<Int16>.size
            var chunk = [Int16](repeating: 0, count: count)
            chunk.withUnsafeMutableBytes { rawBuf in
                if let baseAddr = rawBuf.baseAddress {
                    CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: byteLength, destination: baseAddr)
                }
            }
            samples.append(contentsOf: chunk)
        }
        return samples
    }

    private nonisolated static func buildLoopedAudioSamples(source: [Int16], targetDurationSeconds: Double) -> [Int16] {
        let srcFrames = source.count / audioChannels
        let totalFrames = max(1, Int(targetDurationSeconds * audioSampleRate))
        guard srcFrames > 0 else {
            return [Int16](repeating: 0, count: totalFrames * audioChannels)
        }

        let xfadeFrames = min(srcFrames / 4, Int(0.35 * audioSampleRate))
        let strideFrames = max(1, srcFrames - xfadeFrames)
        let fadeInFrames = min(totalFrames / 4, Int(0.5 * audioSampleRate))
        let fadeOutFrames = min(totalFrames / 3, Int(1.2 * audioSampleRate))

        var output = [Int16](repeating: 0, count: totalFrames * audioChannels)

        for f in 0..<totalFrames {
            let loopIdx = f / strideFrames
            let pos = f % strideFrames

            var env = 1.0
            if fadeInFrames > 0 && f < fadeInFrames {
                env *= Double(f) / Double(fadeInFrames)
            }
            let remain = totalFrames - 1 - f
            if fadeOutFrames > 0 && remain < fadeOutFrames {
                env *= Double(remain) / Double(fadeOutFrames)
            }

            for ch in 0..<audioChannels {
                let headSample = Double(source[min(srcFrames - 1, pos) * audioChannels + ch])
                var mixed = headSample

                // 循环衔接处做 0.35 秒交叉淡化，避免出现接缝咔哒声
                if loopIdx > 0 && xfadeFrames > 0 && pos < xfadeFrames {
                    let tailFrame = min(srcFrames - 1, srcFrames - xfadeFrames + pos)
                    let tailSample = Double(source[tailFrame * audioChannels + ch])
                    let t = Double(pos) / Double(xfadeFrames)
                    mixed = tailSample * (1.0 - t) + headSample * t
                }

                let scaled = Int(round(mixed * env))
                let clamped = max(Int(Int16.min), min(Int(Int16.max), scaled))
                output[f * audioChannels + ch] = Int16(clamped)
            }
        }

        return output
    }

    private nonisolated static func appendAudioSamples(_ samples: [Int16], to input: AVAssetWriterInput) {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: audioSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: UInt32(audioChannels * 2),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(audioChannels * 2),
            mChannelsPerFrame: UInt32(audioChannels),
            mBitsPerChannel: 16,
            mReserved: 0
        )

        var formatDesc: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        ) == noErr, let formatDesc else {
            return
        }

        let totalFrames = samples.count / audioChannels
        let chunkFrames = 1024
        var frameOffset = 0

        while frameOffset < totalFrames {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.004)
            }

            let framesThisChunk = min(chunkFrames, totalFrames - frameOffset)
            let startIdx = frameOffset * audioChannels
            let endIdx = (frameOffset + framesThisChunk) * audioChannels
            let byteLength = (endIdx - startIdx) * MemoryLayout<Int16>.size

            var blockBuffer: CMBlockBuffer?
            guard CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: byteLength,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: byteLength,
                flags: 0,
                blockBufferOut: &blockBuffer
            ) == noErr, let blockBuffer else {
                break
            }

            samples.withUnsafeBytes { rawBuf in
                if let baseAddr = rawBuf.baseAddress {
                    let slicePtr = baseAddr.advanced(by: startIdx * MemoryLayout<Int16>.size)
                    CMBlockBufferReplaceDataBytes(
                        with: slicePtr,
                        blockBuffer: blockBuffer,
                        offsetIntoDestination: 0,
                        dataLength: byteLength
                    )
                }
            }

            let pts = CMTime(value: Int64(frameOffset), timescale: Int32(audioSampleRate))
            var sampleBuffer: CMSampleBuffer?
            guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault,
                dataBuffer: blockBuffer,
                formatDescription: formatDesc,
                sampleCount: framesThisChunk,
                presentationTimeStamp: pts,
                packetDescriptions: nil,
                sampleBufferOut: &sampleBuffer
            ) == noErr, let sampleBuffer else {
                break
            }

            if !input.append(sampleBuffer) {
                break
            }
            frameOffset += framesThisChunk
        }
    }

    // MARK: - 片段渲染 1：异步加载轨道与方向校正并合成到 1080x1440 画布

    private nonisolated static func appendVideoAsset(
        _ asset: AVAsset,
        maxSeconds: Double,
        overlayImage: UIImage?,
        startFrameIndex: Int64,
        writerInput: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        ciContext: CIContext
    ) async -> Int64 {
        guard let videoTrack = (try? await asset.loadTracks(withMediaType: .video))?.first,
              let composition = try? await AVVideoComposition.videoComposition(withPropertiesOf: asset),
              let reader = try? AVAssetReader(asset: asset) else {
            return startFrameIndex
        }

        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ]
        let trackOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: [videoTrack],
            videoSettings: outputSettings
        )
        trackOutput.videoComposition = composition
        trackOutput.alwaysCopiesSampleData = false

        guard reader.canAdd(trackOutput) else { return startFrameIndex }
        reader.add(trackOutput)
        guard reader.startReading() else { return startFrameIndex }

        let targetFrameCount = Int64(maxSeconds * Double(fps))
        var rawFrames: [CIImage] = []

        while reader.status == .reading, let sampleBuffer = trackOutput.copyNextSampleBuffer() {
            if let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
                rawFrames.append(CIImage(cvPixelBuffer: pixelBuffer))
            }
            if rawFrames.count >= Int(maxSeconds * 60) {
                reader.cancelReading()
                break
            }
        }

        guard !rawFrames.isEmpty else { return startFrameIndex }

        let overlayCI = overlayImage.flatMap { CIImage(image: $0) }
        var frameIdx = startFrameIndex
        let totalOut = min(targetFrameCount, max(Int64(rawFrames.count), 45))

        for i in 0..<totalOut {
            let srcIdx = min(rawFrames.count - 1, Int(Double(i) / Double(totalOut) * Double(rawFrames.count)))
            let srcCI = rawFrames[srcIdx]

            let fadeAlpha = computeEdgeFadeAlpha(frameOffset: i, totalFrames: totalOut)
            var composed = composeBlurredFillAndSharpFit(source: srcCI, zoomScale: 1.0, fadeAlpha: fadeAlpha)

            if let overlayCI {
                composed = overlayCI.composited(over: composed)
            }

            if writeCIImage(composed, frameIndex: frameIdx, writerInput: writerInput, adaptor: adaptor, ciContext: ciContext) {
                frameIdx += 1
            }
        }

        return frameIdx
    }

    // MARK: - 片段渲染 2：静态高清照片 Ken Burns 缓慢推拉运镜

    private nonisolated static func appendKenBurnsPhoto(
        _ image: UIImage,
        durationSeconds: Double,
        zoomIn: Bool,
        startFrameIndex: Int64,
        writerInput: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        ciContext: CIContext
    ) -> Int64 {
        guard let baseCI = CIImage(image: image) else { return startFrameIndex }

        let totalFrames = Int64(durationSeconds * Double(fps))
        var frameIdx = startFrameIndex

        for i in 0..<totalFrames {
            let progress = Double(i) / Double(max(1, totalFrames - 1))
            let scale = zoomIn ? (1.0 + 0.09 * progress) : (1.09 - 0.09 * progress)
            let fadeAlpha = computeEdgeFadeAlpha(frameOffset: i, totalFrames: totalFrames)

            let composed = composeBlurredFillAndSharpFit(source: baseCI, zoomScale: scale, fadeAlpha: fadeAlpha)
            if writeCIImage(composed, frameIndex: frameIdx, writerInput: writerInput, adaptor: adaptor, ciContext: ciContext) {
                frameIdx += 1
            }
        }

        return frameIdx
    }

    // MARK: - CoreImage 画面合成（毛玻璃氛围底图 + 清晰主体居中 + 边缘叠化渐变）

    private nonisolated static func composeBlurredFillAndSharpFit(
        source: CIImage,
        zoomScale: Double,
        fadeAlpha: Double
    ) -> CIImage {
        let canvasRect = CGRect(origin: .zero, size: outputSize)
        let srcExtent = source.extent
        guard srcExtent.width > 0, srcExtent.height > 0 else {
            return CIImage(color: .black).cropped(to: canvasRect)
        }

        let fillScale = max(outputSize.width / srcExtent.width, outputSize.height / srcExtent.height) * 1.15
        let bgTransform = CGAffineTransform(translationX: -srcExtent.midX, y: -srcExtent.midY)
            .scaledBy(x: fillScale, y: fillScale)
            .translatedBy(x: canvasRect.midX, y: canvasRect.midY)
        let blurredBg = source
            .transformed(by: bgTransform)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 28)
            .cropped(to: canvasRect)

        let dimOverlay = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.35)).cropped(to: canvasRect)
        let bgLayer = dimOverlay.composited(over: blurredBg)

        let fitScale = min(outputSize.width / srcExtent.width, outputSize.height / srcExtent.height) * CGFloat(zoomScale)
        let fgTransform = CGAffineTransform(translationX: -srcExtent.midX, y: -srcExtent.midY)
            .scaledBy(x: fitScale, y: fitScale)
            .translatedBy(x: canvasRect.midX, y: canvasRect.midY)
        let fgLayer = source.transformed(by: fgTransform).cropped(to: canvasRect)

        var merged = fgLayer.composited(over: bgLayer)

        if fadeAlpha < 0.999 {
            let blackFade = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: CGFloat(1.0 - fadeAlpha)))
                .cropped(to: canvasRect)
            merged = blackFade.composited(over: merged)
        }

        return merged
    }

    private nonisolated static func computeEdgeFadeAlpha(frameOffset: Int64, totalFrames: Int64) -> Double {
        let fadeFrames: Int64 = 10
        if frameOffset < fadeFrames {
            return Double(frameOffset + 1) / Double(fadeFrames)
        }
        let remain = totalFrames - 1 - frameOffset
        if remain < fadeFrames {
            return Double(remain + 1) / Double(fadeFrames)
        }
        return 1.0
    }

    private nonisolated static func writeCIImage(
        _ image: CIImage,
        frameIndex: Int64,
        writerInput: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        ciContext: CIContext
    ) -> Bool {
        while !writerInput.isReadyForMoreMediaData {
            Thread.sleep(forTimeInterval: 0.004)
        }

        guard let pool = adaptor.pixelBufferPool else { return false }
        var bufferOut: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &bufferOut)
        guard let pixelBuffer = bufferOut else { return false }

        ciContext.render(
            image,
            to: pixelBuffer,
            bounds: CGRect(origin: .zero, size: outputSize),
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        let pts = CMTime(value: frameIndex, timescale: fps)
        return adaptor.append(pixelBuffer, withPresentationTime: pts)
    }

    // MARK: - 辅助工具：渲染片头标题叠加层 & 读取相册原图/视频

    @MainActor
    private static func renderTitleOverlayImage(title: String, dateText: String, canvasSize: CGSize) -> UIImage? {
        let view = VStack {
            Spacer()
            VStack(alignment: .leading, spacing: 6) {
                Text(dateText.uppercased())
                    .font(.system(size: 24, weight: .bold))
                    .tracking(2.0)
                    .foregroundStyle(.white.opacity(0.85))
                Text(title)
                    .font(.system(size: 46, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 48)
            .padding(.vertical, 36)
            .background(
                LinearGradient(
                    colors: [.clear, .black.opacity(0.75)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .frame(width: canvasSize.width, height: canvasSize.height)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 1.0
        return renderer.uiImage
    }

    private nonisolated static func fetchHighResUIImage(for asset: PHAsset, maxDimension: CGFloat) async -> UIImage? {
        await withCheckedContinuation { continuation in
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
            ) { img, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if isDegraded { return }
                continuation.resume(returning: img)
            }
        }
    }

    private nonisolated static func fetchAVAsset(for asset: PHAsset) async -> AVAsset? {
        await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                continuation.resume(returning: avAsset)
            }
        }
    }
}
