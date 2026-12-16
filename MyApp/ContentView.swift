import SwiftUI
import Photos
import PhotosUI
import UIKit

// MARK: - 统一导航路由

private enum AppRoute: Hashable {
    case cleanup
    case agent
    case memory
    case photoDetail(String)
}

// MARK: - 主页面（纯 SwiftUI 展示层）

struct ContentView: View {

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var photoService = PhotoLibraryService()
    @State private var navPath: [AppRoute] = []
    @State private var pickedMediaItem: PhotosPickerItem?

    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 8),
        count: 3
    )

    var body: some View {
        NavigationStack(path: $navPath) {
            VStack(spacing: 14) {
                HStack {
                    Label(
                        "相册权限：\(statusText)",
                        systemImage: photoService.hasPhotoAccess ? "checkmark.shield" : "lock"
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                    Spacer()
                }

                if photoService.hasPhotoAccess {
                    HStack(spacing: 12) {
                        CountCard(
                            title: "照片",
                            count: photoService.photoCount,
                            symbol: "photo"
                        )
                        CountCard(
                            title: "视频",
                            count: photoService.videoCount,
                            symbol: "video"
                        )
                    }

                    MetadataSummaryBar(metadataIndex: photoService.metadataIndex)

                    HStack(spacing: 10) {
                        Button {
                            navPath.append(.agent)
                        } label: {
                            Label("AI 相册管家", systemImage: "text.magnifyingglass")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)

                        PhotosPicker(
                            selection: $pickedMediaItem,
                            matching: .any(of: [.images, .videos]),
                            photoLibrary: .shared()
                        ) {
                            Label("全库选片/视频", systemImage: "photo.stack")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.bordered)
                    }

                    if photoService.authStatus == .limited {
                        HStack {
                            Label(
                                "仅统计你授权的 \(photoService.photoCount) 张照片",
                                systemImage: "info.circle"
                            )
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                            Spacer()

                            Button("增减授权照片") {
                                photoService.presentLimitedLibraryPicker()
                            }
                            .font(.footnote.weight(.medium))
                        }
                    }

                    HStack {
                        Button {
                            photoService.reloadAssets()
                        } label: {
                            Label("刷新相册", systemImage: "arrow.clockwise")
                        }

                        Spacer()

                        Button {
                            photoService.openAppSettings()
                        } label: {
                            Label("管理权限", systemImage: "gearshape")
                        }
                    }
                    .font(.subheadline)

                    if photoService.photoCount == 0 {
                        VStack(spacing: 12) {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.system(size: 42))
                                .foregroundStyle(.secondary)
                            Text("当前授权范围内没有照片")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: 8) {
                                ForEach(photoService.recentPhotoIDs, id: \.self) { assetID in
                                    Button {
                                        navPath.append(.photoDetail(assetID))
                                    } label: {
                                        PhotoGridCell(
                                            assetID: assetID,
                                            photoService: photoService
                                        )
                                    }
                                    .buttonStyle(ThumbnailPressStyle())
                                }
                            }
                            .padding(.bottom, 16)
                        }
                    }
                } else {
                    Spacer()
                    VStack(spacing: 16) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 48))
                            .foregroundStyle(.secondary)

                        Text("需要照片访问权限")
                            .font(.headline)

                        if photoService.authStatus == .denied {
                            Text("你之前拒绝了照片访问，请前往系统设置开启权限。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)

                            Button("前往系统设置") {
                                photoService.openAppSettings()
                            }
                            .buttonStyle(.borderedProminent)
                        } else if photoService.authStatus == .restricted {
                            Text("当前设备或系统策略限制了照片访问。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            Button("授权并读取我的相册") {
                                photoService.requestAuthorization()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    Spacer()
                }
            }
            .padding()
            .navigationTitle("wml-photo")
            .toolbar {
                if photoService.hasPhotoAccess {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            navPath.append(.memory)
                        } label: {
                            Label("AI 记忆馆", systemImage: "brain.head.profile")
                        }

                        Button {
                            navPath.append(.cleanup)
                        } label: {
                            Label("智能体检", systemImage: "sparkles")
                        }
                    }
                }
            }
            .navigationDestination(for: AppRoute.self) { route in
                switch route {
                case .cleanup:
                    QualityCleanupView(
                        photoService: photoService,
                        analyzer: photoService.qualityAnalyzer
                    )
                case .agent:
                    PhotoAgentView(
                        photoService: photoService,
                        arkService: photoService.arkService,
                        onOpenDetail: { assetID in
                            navPath.append(.photoDetail(assetID))
                        }
                    )
                case .memory:
                    AIMemoryGalleryView(
                        photoService: photoService,
                        memoryStore: photoService.aiMemory,
                        arkService: photoService.arkService,
                        onOpenDetail: { assetID in
                            navPath.append(.photoDetail(assetID))
                        }
                    )
                case .photoDetail(let assetID):
                    PhotoDetailAIView(
                        assetID: assetID,
                        photoService: photoService,
                        arkService: photoService.arkService
                    )
                }
            }
            .onChange(of: pickedMediaItem) { _, newItem in
                if let assetID = newItem?.itemIdentifier {
                    pickedMediaItem = nil
                    navPath.append(.photoDetail(assetID))
                }
            }
            .onAppear {
                photoService.refreshAuthorizationStatus()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    photoService.refreshAuthorizationStatus()
                }
            }
        }
    }

    private var statusText: String {
        switch photoService.authStatus {
        case .authorized: return "完全访问"
        case .limited: return "部分访问"
        case .denied: return "已拒绝"
        case .restricted: return "受系统限制"
        case .notDetermined: return "未请求"
        @unknown default: return "未知"
        }
    }
}

// MARK: - 缩略图按压视觉反馈样式

private struct ThumbnailPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - 独立缩略图单元格

private struct PhotoGridCell: View {

    let assetID: String
    @ObservedObject var photoService: PhotoLibraryService

    @State private var image: UIImage?
    @State private var isCloudOnly = false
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
                } else if isCloudOnly {
                    VStack(spacing: 5) {
                        Image(systemName: "icloud")
                            .font(.title2)
                        Text("仅在 iCloud")
                            .font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .onAppear {
                loadThumbnail()
            }
            .onDisappear {
                photoService.thumbnailLoader.cancelRequest(requestID)
                requestID = PHInvalidImageRequestID
            }
            .onChange(of: assetID) { _, _ in
                image = nil
                isCloudOnly = false
                loadThumbnail()
            }
    }

    private func loadThumbnail() {
        guard image == nil,
              let asset = photoService.asset(for: assetID) else {
            return
        }

        requestID = photoService.thumbnailLoader.requestThumbnail(
            for: asset,
            targetSize: CGSize(width: 360, height: 360)
        ) { fetchedImage, inCloud in
            if let fetchedImage {
                self.image = fetchedImage
            } else if inCloud {
                self.isCloudOnly = true
            }
        }
    }
}

// MARK: - 数量统计卡片

private struct CountCard: View {

    let title: String
    let count: Int
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Text(count.formatted())
                .font(.title2.weight(.semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            .thinMaterial,
            in: RoundedRectangle(cornerRadius: 14)
        )
    }
}

// MARK: - 元数据索引摘要栏（Phase 1.0）

private struct MetadataSummaryBar: View {

    @ObservedObject var metadataIndex: PhotoMetadataIndex

    var body: some View {
        HStack(spacing: 12) {
            Label("截图 \(metadataIndex.screenshotIDs.count)", systemImage: "camera.viewfinder")
            Label("连拍 \(metadataIndex.burstKeyIDs.count)", systemImage: "square.stack.3d.down.right")
            Label("低分小图 \(metadataIndex.lowResIDs.count)", systemImage: "arrow.down.right.and.arrow.up.left")
            Spacer()
            Text(metadataIndex.isIndexing ? "索引中..." : "\(metadataIndex.lastBuildDurationMs)ms")
                .monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}
