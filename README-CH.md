<div align="center">

# wml-photo

**端云协同 · 本地优先的 iOS AI 智能相册与 1080P 时光导演**

*离线 Vision 相似去重 · 零图片上传语义搜图 · 自动二次元转译绕开真人拦截的混剪大片*

[English](./README.md) · [简体中文](./README_CN.md)

[![iOS](https://img.shields.io/badge/iOS-17.0%2B-blue?logo=apple)](https://developer.apple.com/ios/)
[![Swift](https://img.shields.io/badge/Swift-6%20Concurrency-orange?logo=swift)](https://swift.org/)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](./LICENSE)
[![PRs Welcome](https://img.shields.io/badge/PRs-welcome-brightgreen.svg)](https://github.com/wangmenglongpre-boop/wml-photo/pulls)

<!--
录好无隐私风险（无系统通知、无真实人脸/敏感信息）的演示素材放入 ./assets/ 后，取消下方注释即可显示：
<video src="./assets/demo.mp4" controls autoplay loop muted width="320"></video>
![wml-photo Demo](./assets/demo.gif)
-->

</div>

---

## 项目简介

大多数 AI 相册需要先把整库照片上传到云端；而用图生视频模型生成家庭回忆时，又常常撞上云端**真人肖像拦截**。

**wml-photo** 通过**端云混合（Edge-Cloud Hybrid）**架构同时解决这两个痛点：

* **零图片上传语义搜图**：元数据索引、质量体检、相似聚类与 OCR 全部在手机本地离线完成；大模型只接收你输入的**纯文本查询词**来解析时间范围与同义词簇。
* **「2+1」混合导演剪辑**：本地检测到正脸、侧脸或人体轮廓时，自动先调用 **Seedream** 将片头首帧转为二次元动画剧照，再交给 **Seedance** 生成带风格配乐的动态开场，最后在本地将片头与**未修改的真实合影/实拍视频**混剪导出为 1080P MP4；即便云端风控仍拒绝，也会无感降级为纯本地 1080P Ken Burns 运镜大片。
* **Swift 6 零警告高性能混剪**：`LocalMovieComposer` 采用 1/4 降采样预缓存背景、`autoreleasepool` 流式解码与音视频实时交织 AAC 写入，兼顾出片速度与内存安全。

## 离线免 Key 能力 vs. 可选云端增强

| 功能模块 | 100% 离线（无需 API Key） | 可选云端 AI（火山方舟 Ark API） |
| --- | :---: | :---: |
| 智能体检（虚焦 / 过暗 / 过曝 / 截图安全清理） | 支持 | — |
| 相似照片留优去重（`VNFeaturePrint` 聚类） | 支持 | — |
| 元数据秒级索引与本地 OCR 检索 | 支持 | — |
| 本地沙盒 AI 记忆库与标签筛选 | 支持 | — |
| 自然语言口语搜图（仅传纯文本） | — | Doubao Vision 意图解析 |
| 单张照片 / 视频多关键帧理解 | — | Doubao Vision |
| 杂志风图文海报（`ImageRenderer`） | 支持（本地排版） | Seedream（风格化升级） |
| 1080P 回忆大片（`LocalMovieComposer`） | 支持（Ken Burns 兜底） | Seedream + Seedance（`generate_audio: true`） |

<!--
## 功能截图

| AI 记忆馆与创作工坊 | 零上传语义搜图 | 相似照片留优去重 |
| :---: | :---: | :---: |
| ![Studio](./assets/screenshot-studio.png) | ![Search](./assets/screenshot-search.png) | ![Dedup](./assets/screenshot-dedup.png) |
-->

## 架构设计

```text
┌─────────────────────────────────────────────────────────────────────────┐
│                       iPhone 本地端（100% 离线）                         │
│  • PhotoKit 元数据索引          • Apple Vision 图像分类 / OCR / 质量评分  │
│  • 人脸 + 人体双重离线安全检测  • VNFeaturePrint 相似照片聚类留优去重     │
│  • EXIF / GPS 元数据本地剥离    • AVFoundation + CoreImage 1080P 混剪    │
└────────────────────────────────────┬────────────────────────────────────┘
                                     │ 脱敏 JPEG / 纯文本搜图词
                                     ▼
┌─────────────────────────────────────────────────────────────────────────┐
│                     火山方舟云端大模型（用户自填 Key）                    │
│  • Doubao Vision   → 多模态理解、搜索意图拆词、智能挑片策展              │
│  • Doubao Seedream → 单图修图、杂志海报优化、二次元动画转译              │
│  • Doubao Seedance → 音画同出动态片头与风格自适应 BGM 生成               │
└─────────────────────────────────────────────────────────────────────────┘
```

### 核心工程实践

* **人脸 + 人体双重离线检测**：同时运行 `VNDetectFaceRectanglesRequest` 与 `VNDetectHumanRectanglesRequest`，减少漏检侧脸、背影与远景人体。
* **本地彻底脱敏**：图像离开手机前均经 `UIGraphicsImageRenderer` 重绘并压缩为纯净 JPEG，彻底剥离 EXIF 与 GPS 定位信息。
* **音视频实时交织写入**：从 Seedance 开场提取 PCM 音轨，做 0.35s 交叉淡化循环与首尾淡入淡出，通过无状态值类型 `InterleavedAudioStreamer` 每 4 帧视频交织写入 AAC 音频块，并激活 `.playback` 会话支持静音键下播放。
* **精简云端往返**：`generateHybridMemoryVideo` 直接复用智能挑片阶段的动态与配乐指令，省去重复提示词改写调用，轮询间隔优化至 2 秒。
* **适配 Swift 6 与新版 AVFoundation**：已适配默认 `MainActor` 隔离与异步 API（`loadTracks(withMediaType:)`、`AVVideoComposition.videoComposition(withPropertiesOf:)`），消除并发隔离警告。

## 工程目录结构

```text
wml-photo/
├── README.md
├── README_CN.md
├── LICENSE
├── CONTRIBUTING.md
├── SECURITY.md
├── .gitignore
├── wml_photos_test.xcodeproj/
└── MyApp/
    ├── MyApp.swift                  # 应用入口
    ├── ContentView.swift            # 首页统计与导航路由
    ├── Assets.xcassets/             # 应用图标与资源
    ├── PhotoLibraryService.swift    # PhotoKit 权限、相册读取与状态管理
    ├── PhotoMetadataIndex.swift     # 本地元数据秒级索引
    ├── PhotoAIMemoryStore.swift     # 本地沙盒 AI 记忆库与加权检索
    ├── PhotoQualityAnalyzer.swift   # 虚焦/曝光/截图质量分析
    ├── PhotoThumbnailLoader.swift   # 缩略图加载与缓存
    ├── ArkAIService.swift           # 火山方舟客户端（理解 / Seedream / Seedance）
    ├── LocalMovieComposer.swift     # 1080P 音视频交织混合导演剪辑引擎
    ├── PhotoDetailAIView.swift      # 单图/视频 AI 影像工坊
    ├── PhotoAgentView.swift         # AI 相册管家（语义搜图与多图创作）
    ├── AIMemoryGalleryView.swift    # AI 记忆馆与 AI 时光创作工坊
    ├── QualityCleanupView.swift     # 智能体检清理工作台
    └── SimilarPhotoFinderView.swift # 相似照片留优去重
```

## 快速运行

1. **环境要求**：macOS、支持 Swift 6 的 Xcode、iOS 真机并授权相册权限（建议在 `wml_photos_test.xcodeproj` 中核对 Deployment Target，推荐 iOS 17.0+）。
2. **克隆与打开工程**：
   ```bash
   git clone [https://github.com/wangmenglongpre-boop/wml-photo.git](https://github.com/wangmenglongpre-boop/wml-photo.git)
   cd wml-photo
   open wml_photos_test.xcodeproj
   ```
3. **配置签名**：在 Xcode 选中 `wml_photos_test` → `TARGETS` → `Signing & Capabilities`，勾选 **Automatically manage signing**，选择你的 Apple ID Team 并设置唯一的 `Bundle Identifier`。
   * *提示*：免费个人 Apple 账号签名的有效期为 **7 天**，到期后重新连接手机按 `Cmd + R` 覆盖续签即可（请勿先卸载 App，以免清空本地记忆库与配置）。首次运行需在手机 **设置 → 通用 → VPN 与设备管理** 中信任开发者账号。
4. **按需配置云端模型**：运行后点击任意照片 → **AI 影像工坊** → 右上角 **「模型配置」**，填入火山方舟 `API Key` 及对应模型接入点 ID（生视频推荐使用支持音画同出的 `doubao-seedance-1-5-pro` 或 `2-0` 系列）。

## 后续规划

- [ ] 将 API Key 存储从 `@AppStorage`（`UserDefaults`）迁移至 iOS **Keychain**
- [ ] 混剪实拍短视频时保留现场原声，并自动压低 AI 背景乐（Ducking）
- [ ] 增加常驻跨日自选图影进入创作工坊的入口
- [ ] 兼容通用 OpenAI 格式的 Vision 接口
- [ ] 将内部工程与目录名由 `wml_photos_test` 统一整理为 `wml-photo`

## 隐私、免责声明与第三方服务

* **自带密钥（BYOK）**：本仓库不包含任何内置 API Key 或云端接入点；API 调用费用、配额及内容审核规则由用户个人火山方舟账户协议约束。
* **无作者自建服务端**：所有本地功能均在手机端完成；云端请求从你的设备直接发送至你在 App 内配置的接口地址。
* **安全删除机制**：智能体检与相似去重仅将照片移入系统「最近删除」，不会绕过 iOS 系统确认弹窗。

## 贡献与安全

* 提交 PR 前请阅读 [CONTRIBUTING.md](./CONTRIBUTING.md)。
* 安全与隐私问题反馈请参考 [SECURITY.md](./SECURITY.md)。

## 开源协议

基于 [MIT License](./LICENSE) 开源 © 2026 `wangmenglongpre-boop`。
