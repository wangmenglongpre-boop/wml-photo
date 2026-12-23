<div align="center">

# wml-photo

### 把 iPhone 相册，变成 AI 导演。

**用一句话找回照片，留下最好的一张，再把平凡的一天剪成回忆。**

`SwiftUI` · `本地 PhotoKit + Vision` · `Seedream + Seedance` · `1080 × 1440 MP4`

[English](./README.md) · [功能亮点](#你可以用它做什么) · [架构设计](#架构设计) · [快速运行](#快速运行)

<img src="./assets/readme/hero.jpg" alt="wml-photo：把 iPhone 相册变成 AI 导演，使用作者提供的相册与回忆大片概念素材" width="100%">

**本地找到回忆，AI 帮你创作。**

如果这也是你想要的相册，欢迎 [点一个 Star](https://github.com/wangmenglongpre-boop/wml-photo/stargazers)，一起把它做出来。

</div>

## 从「存了很多照片」到「找回一个故事」

“帮我找上次旅行拍的海边晚霞。”<br>
“这几张连拍，哪张值得留下？”<br>
“把那一天做成海报和一段回忆短片。”

**wml-photo 把搜图、整理和创作串在一个原生 iOS 应用里。** 元数据、图像分类、OCR 和相似特征在手机上处理，需要理解与创作时再调用云端模型。

## 先看产品

| 看见你的相册 | 留下最好的一张 | 用一句话找照片 | 把回忆串成故事 |
| :---: | :---: | :---: | :---: |
| <img src="./assets/readme/album-overview.jpg" alt="AI 生成的相册首页概念图" width="190"> | <img src="./assets/readme/smart-cleanup.jpg" alt="AI 生成的智能体检与相似照片分组概念图" width="190"> | <img src="./assets/readme/semantic-search.jpg" alt="AI 生成的自然语言搜图概念图" width="190"> | <img src="./assets/readme/ai-memory.jpg" alt="AI 生成的记忆馆与当日故事概念图" width="190"> |
| **相册总览** | **智能体检** | **AI 相册管家** | **AI 记忆馆** |

*以上为作者提供的 AI 生成产品概念图，用于展示产品方向，并非当前版本的实机截图；图片中的数量、耗时与界面细节均为示意。*

## 你可以用它做什么

| 场景 | 体验 | 处理位置 |
| --- | --- | --- |
| **找回一张照片** | 按时间和元数据筛选，匹配场景标签、截图文字与已保存的 AI 记忆。 | 图片本地匹配；可选云端意图解析只接收搜索文本。 |
| **留下最好的一张** | 分析模糊、曝光和视觉相似度，给出可逐项审核的整理候选。 | 手机本地 PhotoKit + Vision。 |
| **给照片一个新风格** | 理解图像或视频，修图、转动画风格，升级杂志感海报。 | 本地排版与预览 + Doubao / Seedream。 |
| **剪一段回忆大片** | AI 生成开场，再接上真实照片和视频；有音轨时，将开场配乐铺到成片。 | Seedream / Seedance + 本地 AVFoundation。 |
| **积累自己的记忆馆** | 保存理解结果、标题、故事和当日回忆，供后续浏览与检索。 | 本地 JSON。 |

### 「2+1」混合导演剪辑

```text
选一天 → AI 挑片与编写故事 → 生成 AI 动态开场
                                     ↓
                   真实照片 + 实拍视频 + 可用的 AI 配乐
                                     ↓
                      本地 1080 × 1440 MP4 成片
```

本地混剪器加入 Ken Burns 缓慢推拉运镜、模糊背景填充、标题叠加和片段边缘淡化。Seedance 返回音轨时，提取并循环铺底；人物首帧可先通过 Seedream 转为动画风格。云端开场失败时，流程可以继续采用本地混剪。

实际效果仍取决于模型能力和供应商内容规则。动画风格转译会把选中画面发送给 Seedream，不代表人像已完全匿名化，也不保证云端接受所有输入。

## 架构设计

```mermaid
flowchart LR
    subgraph Device["iPhone · 本地处理"]
        Library["PhotoKit 相册"]
        Index["元数据 · Vision · OCR"]
        Search["搜图与清理候选"]
        Memory["本地 JSON 记忆"]
        Composer["AVFoundation + CoreImage"]
        Preview["海报 / 视频预览"]
        Library --> Index --> Search
        Library --> Composer
        Memory --> Search
        Composer --> Preview
    end

    subgraph Cloud["火山方舟 · 用户配置模型"]
        Doubao["理解与挑片策展"]
        Seedream["图像风格化"]
        Seedance["动态开场 + 可选音轨"]
        Doubao --> Seedream --> Seedance
    end

    Library -->|"选定的缩放图片 / 视频关键帧"| Doubao
    Seedance -->|"下载生成片段"| Composer
    Doubao -->|"标题、标签与故事"| Memory
```

**本地优先，按需调用云端。** 索引、图片匹配、OCR、质量分析、记忆保存和混剪在设备上运行。云端搜索解析只接收文本；图像理解与创作会发送选定的图片或视频关键帧。仅存于 iCloud 的素材也可能需要 PhotoKit 下载。

<details>
<summary><strong>代码入口与当前范围</strong></summary>

| 模块 | 职责 |
| --- | --- |
| [PhotoLibraryService](./MyApp/PhotoLibraryService.swift) | 相册权限、查询、缩略图与变化处理。 |
| [PhotoMetadataIndex](./MyApp/PhotoMetadataIndex.swift) | 日期、收藏、截图、连拍和尺寸等元数据。 |
| [PhotoAgentView](./MyApp/PhotoAgentView.swift) | 本地视觉 / OCR 索引与自然语言搜图。 |
| [PhotoQualityAnalyzer](./MyApp/PhotoQualityAnalyzer.swift) | 图像质量与相似特征分析。 |
| [PhotoAIMemoryStore](./MyApp/PhotoAIMemoryStore.swift) | JSON 记忆与检索。 |
| [ArkAIService](./MyApp/ArkAIService.swift) | 理解、策展、Seedream 与 Seedance。 |
| [LocalMovieComposer](./MyApp/LocalMovieComposer.swift) | 本地渲染、音频循环和 MP4 导出。 |
| [AIMemoryGalleryView](./MyApp/AIMemoryGalleryView.swift) | 当日挑片、海报、视频预览与联动保存。 |

当前视觉索引优先处理最近 **1,000** 项，视觉检索最多显示 **36** 个结果，智能体检默认扫描最近 **300 张照片**。这些数字是当前实现范围，不是准确率或速度指标。

清理候选需要人工复核。保留保护、扫描数量对账、有声混剪稳定性与任务恢复仍在完善。

</details>

## 快速运行

**当前工程要求：iOS 26.0+**，macOS，以及支持仓库 `project.xcproj` 格式的 Xcode。已经验证的构建环境为 **Xcode 27.3**。

```bash
git clone https://github.com/wangmenglongpre-boop/wml-photo.git
cd wml-photo
open wml_photos_test.xcodeproj
```

1. 选择 **`wml-photo`** Scheme 和你的 iPhone。
2. 在 **Signing & Capabilities** 中选择自己的开发 Team，并设置合适的 Bundle Identifier。
3. 按 **Cmd + R** 运行，授权访问系统相册。
4. 先体验本地相册、索引与体检。
5. 使用云端创作时，打开任意照片 → **AI 影像工坊 → 模型配置**，填写自己的方舟 API Key 及可用的理解、生图、生视频模型或接入点。

`generate_audio` 是否可用取决于模型。只有生成开场实际包含音轨，最终混剪才会使用 AI 配乐。

<details>
<summary><strong>只编译，不签名安装</strong></summary>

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

已提交工程采用 `SWIFT_VERSION = 5.0`、approachable concurrency 与默认 MainActor 隔离；使用新版 Xcode 不代表工程已经启用 Swift 6 完整严格并发检查。

</details>

## 仓库结构

```text
wml-photo/
├── README.md                         # English
├── README-CN.md                      # 简体中文
├── assets/readme/                    # 概念图与展示封面
├── wml_photos_test.xcodeproj/         # 现有 Xcode 工程
└── MyApp/                            # SwiftUI、相册、视觉与 AI 代码
    └── Assets.xcassets/              # App 图标与运行资源
```

展示图片放在 `assets/readme/`，不增加 App 安装包体积；现有工程和 Swift 文件引用保持一致。

## 接下来一起完善

- [ ] 分别记录云端生成、素材读取、渲染、音频写入和导出的耗时。
- [ ] 完善音视频背压处理、取消与导出稳定性。
- [ ] 保留实拍视频原声，并让背景音乐自动压低。
- [ ] 加强保留保护、跳过项对账与相册权限变化处理。
- [ ] 改进凭据存储与云端任务持久化恢复。
- [ ] 增加跨日自选图影入口，创作自己的回忆。

当前为个人开发原型。相册读取与智能体检已完成初步真机检查，完整创作流程和性能仍需设备验证。

## 数据与模型配置

当前 App 直接连接用户配置的方舟接口，API Key 与模型设置存于设备 AppStorage / UserDefaults，尚未实现后端密钥网关。

上传前会缩放、重绘图片，避免直接携带原文件的 EXIF / GPS 元数据；画面中的人物、文字与场景仍可能传给模型。创作前应确认选定素材和供应商规则，个人凭据应保持在版本库之外。

## 欢迎一起做

欢迎提交混剪性能分析、可靠的音视频调度、PhotoKit 权限验证、搜图案例和清楚的真机测试结果。

[反馈想法](https://github.com/wangmenglongpre-boop/wml-photo/issues) · [提交 PR](https://github.com/wangmenglongpre-boop/wml-photo/pulls) · [点一个 Star](https://github.com/wangmenglongpre-boop/wml-photo/stargazers)
