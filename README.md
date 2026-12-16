# wml-photo · 端云协同 AI 智能相册与时光导演

**wml-photo** 是一个基于 SwiftUI、PhotoKit、Apple Vision 与火山方舟 API 的 iOS 相册应用。相册索引、图像分类、截图 OCR、相似照片分析和视频混剪主要在 iPhone 本地完成；用户触发 AI 理解或影像创作时，应用调用配置的大模型。

目前为个人开发原型。以下描述对应仓库中的实现，不代表所有功能已经通过完整真机验收。

## 架构

```text
iPhone 本地
├── PhotoKit：相册权限、照片/视频查询、缩略图缓存、变化监听
├── 元数据索引：日期、收藏、截图、连拍、分辨率、位置是否存在
├── Apple Vision：图像分类、截图 OCR、质量分析、相似特征、人脸/人体检测
├── 本地 JSON：视觉索引、AI 理解结果、当日回忆记录
└── AVFoundation + CoreImage：图影混剪、Ken Burns 运镜、音频循环与 MP4 导出
                      │
                      │ 搜索意图文本 / 重绘后的图片 / 视频关键帧
                      ▼
火山方舟 API
├── 多模态理解：单图、多帧视频、多图故事、当日策展
├── Seedream：AI 修图、海报风格化、动画风格转译
└── Seedance：动态片头、图生视频、模型支持时生成音频
```

本地检索不会将照片发送给大模型；启用云端意图解析时会发送搜索文本。AI 理解、修图、故事生成和回忆策展会发送所选图像或视频关键帧。素材只存于 iCloud 时，PhotoKit 的部分读取流程可能需要网络。

## 核心功能

### AI 时光创作工坊

- 按日期聚合照片与视频，通过 AI 提炼标题、回忆正文、主题标签和精选素材。
- 使用 SwiftUI `ImageRenderer` 生成图文海报，并支持 Seedream 风格化与原版对比。
- 生成 Seedance 动态开场，再由 `LocalMovieComposer` 在本地混剪照片与实拍视频。
- 当前本地输出为 **1080 × 1440、3:4 竖屏 H.264 MP4**，包含 Ken Burns 推拉运镜、背景填充与片段边缘淡化。
- 视频模型支持且实际输出音轨时，提取音频并循环铺满成片；云端开场生成失败时可降级为本地混剪。
- 通过界面中的保存操作，将海报、成片与回忆记录关联保存。

### AI 相册管家

- 根据时间、收藏、截图和位置等元数据筛选素材。
- 在本地利用 Apple Vision 场景标签、截图 OCR 和 AI 记忆进行匹配。
- 云端搜索意图解析仅发送文本，失败或未配置模型时采用本地解析。
- 当前视觉索引优先处理最近 **1,000** 项，单次视觉检索最多显示 **36** 个结果。
- 选择多张照片后，可调用模型生成故事或社交平台配文。

### 智能体检与相似去重

- 智能体检默认分析最近 **300 张照片**，识别模糊、过暗、过曝、截图及相似组。
- 使用 `VNGenerateImageFeaturePrintRequest` 与清晰度特征进行相似照片聚类。
- 对收藏照片提供保护或优先保留规则，展示推荐保留项及清理候选。
- 删除通过 PhotoKit 提交，系统管理“最近删除”及其恢复规则。

清理建议是算法候选，使用前应逐项复核。跨分类保留保护、扫描跳过项统计和删除前资产复核仍需进一步完善。

### 单图 / 视频 AI 影像工坊与记忆馆

- 单张照片理解，以及视频多关键帧解析。
- Seedream 修图、动画风格转译与 Seedance 图生视频。
- 本地人脸、人体检测辅助选择创作流程。
- AI 理解结果和当日回忆通过本地 JSON 保存，并参与记忆检索。
- 生成结果提供预览与保存入口，原始素材由系统相册管理。

## 仓库结构

保留现有 Xcode 引用与目录布局，Swift 文件目前平铺于 `MyApp/`：

```text
wml-photo/
├── README.md
├── .gitignore
├── wml_photos_test.xcodeproj/
│   ├── project.xcproj
│   └── project.xcworkspace/
└── MyApp/
    ├── MyApp.swift                    # App 入口
    ├── ContentView.swift              # 导航、相册统计与路由
    ├── PhotoLibraryService.swift      # PhotoKit 权限与照片库服务
    ├── PhotoThumbnailLoader.swift     # 缩略图加载与缓存
    ├── PhotoMetadataIndex.swift       # 本地元数据索引
    ├── PhotoAIMemoryStore.swift       # JSON 记忆库与检索
    ├── ArkAIService.swift             # 火山方舟客户端与素材处理
    ├── LocalMovieComposer.swift       # 本地图影混剪
    ├── PhotoDetailAIView.swift        # 单图 / 视频 AI 工坊
    ├── PhotoAgentView.swift           # 本地视觉索引与相册管家
    ├── AIMemoryGalleryView.swift      # 记忆馆与时光创作
    ├── PhotoQualityAnalyzer.swift     # 图片质量分析
    ├── QualityCleanupView.swift       # 智能体检与清理界面
    ├── SimilarPhotoFinderView.swift   # 相似照片检索
    └── Assets.xcassets/               # 图标与界面资源
```

Xcode 工程名为 `wml_photos_test`，App Target / Scheme 为 `wml-photo`。

## 环境要求

- macOS 与 **支持 `project.xcproj` 工程格式的 Xcode**；当前开发与构建环境为 **Xcode 27.3**。
- **iOS 26.0+**，以工程的 `IPHONEOS_DEPLOYMENT_TARGET` 为准。
- iPhone 真机，或安装了对应运行时并准备好测试素材的 iOS Simulator。
- 真机运行需要在 Xcode 中选择自己的开发团队并配置签名。
- 云端功能需要自己的火山方舟 API Key、可用模型或接入点，以及网络连接。

当前工程使用 `SWIFT_VERSION = 5.0`，并启用 approachable concurrency 和默认 MainActor 隔离；不能据此视为已经启用 Swift 6 完整严格并发检查。

## 快速开始

```bash
git clone https://github.com/wangmenglongpre-boop/wml-photo.git
cd wml-photo
open wml_photos_test.xcodeproj
```

1. 在 Xcode 中选择 `wml-photo` Scheme。
2. 在 **Signing & Capabilities** 中设置自己的 Team；必要时修改 Bundle Identifier。
3. 选择 iPhone 设备，按 `Cmd + R` 构建运行。
4. 授予相册访问权限。可使用部分照片授权，并自行准备测试素材。
5. 打开任意照片的 **AI 影像工坊 → 模型配置**，填写 API Key 与理解、生图、生视频模型或接入点 ID。

源码中的个人配置必须保持为空：

```swift
private enum ArkDefaultConfig {
    static let baseURL = "https://ark.cn-beijing.volces.com/api/v3"
    static let apiKey = ""
    static let visionModel = ""
    static let imageGenModel = ""
    static let videoGenModel = ""
}
```

模型是否支持 `generate_audio` 取决于实际接入点。客户端优先请求音频生成，对部分不支持该参数的响应会回退；最终以返回的视频音轨为准。

只验证源码编译、不安装到设备：

```bash
xcodebuild \
  -project wml_photos_test.xcodeproj \
  -scheme wml-photo \
  -configuration Debug \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/wml-photo-derived-data \
  -disableAutomaticPackageResolution \
  CODE_SIGNING_ALLOWED=NO \
  build
```

## 数据与配置边界

- API Key 与模型设置目前保存在设备本地 `@AppStorage` / UserDefaults，运行数据不属于本仓库。
- 当前是客户端直连火山方舟的个人原型，尚未实现后端密钥托管；AppStorage 也不等同于 Keychain。
- 上传前会缩放、重绘图片并编码 JPEG，以避免直接附带原文件的 EXIF / GPS 元数据；画面内的人脸、文字和其他内容仍可能发送给云端。
- 动画风格转译会先将输入画面发送给 Seedream，不能视为完全本地的人像匿名化。
- 视频任务目前依赖客户端轮询；退出 App 后的任务恢复与持久化仍待完善。
- 仓库不包含个人相册、AI 记忆缓存、签名证书、描述文件或个人 API Key。

## 技术栈

- **界面**：SwiftUI、`NavigationStack`、`ImageRenderer`、AVKit。
- **相册与视觉**：Photos / PhotoKit、Vision 图像分类、OCR、人脸 / 人体检测、图像特征向量。
- **多媒体**：AVFoundation 的 `AVAssetWriter` / `AVAssetReader`、CoreImage。
- **网络与存储**：URLSession、JSON、AppStorage。
- **并发**：`async/await`、`Task.detached`、`@MainActor`。

## 当前验证范围与后续工作

相册读取与智能体检曾完成真机初步验证。公开源码中的完整云端创作链路、不同照片权限、任务恢复及清理准确性，需要使用自己的配置和测试素材继续验收。

后续重点为：清理保留规则与数量对账、持久化扫描和权限变化处理、后端密钥托管、上传确认以及云端任务恢复。
