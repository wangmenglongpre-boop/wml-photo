<div align="center">

# wml-photo

### Your photos. Your stories. Your AI director.

**A local-first iOS photo agent for finding moments, keeping the best shots, and making memory movies.**

`SwiftUI` · `PhotoKit + Vision` · `Seedream + Seedance` · `1080 × 1440 MP4`

[简体中文](./README-CN.md) · [Explore the features](#what-you-can-build) · [Architecture](#architecture) · [Run it](#quick-start)

<img src="./assets/readme/hero.jpg" alt="wml-photo: turn an iPhone photo library into an AI director, illustrated with the supplied before-and-after concept artwork" width="100%">

**Search locally. Create with AI. Keep your memories close.**

If this is the kind of photo app you want to build, [give it a Star](https://github.com/wangmenglongpre-boop/wml-photo/stargazers) and follow along.

</div>

## A photo library with a story to tell

“Find the sunset photos from my last trip.”<br>
“Which shot should I keep?”<br>
“Turn that day into a poster and a short movie.”

**wml-photo connects those three moments in one native iOS app.** It uses on-device photo metadata, Vision classification, OCR, and similarity features to organize a library, then brings in cloud models for image understanding and creative work.

## Product preview

| Find your library | Keep the best shots | Search with words | Revisit your stories |
| :---: | :---: | :---: | :---: |
| <img src="./assets/readme/album-overview.jpg" alt="AI-generated concept of the photo library dashboard" width="190"> | <img src="./assets/readme/smart-cleanup.jpg" alt="AI-generated concept of similar-photo grouping and cleanup suggestions" width="190"> | <img src="./assets/readme/semantic-search.jpg" alt="AI-generated concept of natural-language photo search" width="190"> | <img src="./assets/readme/ai-memory.jpg" alt="AI-generated concept of the AI Memory Gallery and daily stories" width="190"> |
| **Library overview** | **Smart Checkup** | **Photo Agent** | **Memory Gallery** |

*These are author-provided, AI-generated product concepts. They illustrate the intended experience; they are not screenshots of the current build. Counts, timings, and interface details in the images are illustrative.*

## What you can build

| Experience | What happens | Where it runs |
| --- | --- | --- |
| **Find a moment** | Filter by time and metadata; match Vision labels, screenshot OCR, and saved AI memories. | Images are matched locally; optional cloud intent parsing receives the query text. |
| **Keep the best shot** | Analyze blur/exposure and group visually similar photos into reviewable cleanup candidates. | On-device PhotoKit + Vision. |
| **Give a photo a new look** | Understand a photo or video, edit an image, or upgrade a magazine-style poster. | Local preview/layout + Doubao / Seedream. |
| **Direct a memory movie** | Generate an AI opening, mix it with real photos and videos, and reuse the opening's audio as BGM when available. | Seedream / Seedance + local AVFoundation composition. |
| **Build a memory gallery** | Save understanding results, titles, stories, and daily memory records for later browsing and search. | Local JSON storage. |

### The hybrid director

```text
Pick a day → Curate the moments → Generate an AI opening
                                          ↓
                 Real photos + real videos + available AI BGM
                                          ↓
                          Local 1080 × 1440 MP4
```

The local composer adds Ken Burns motion, blurred background fill, title overlays, and edge fades. If Seedance produces audio, the app extracts it and loops it beneath the final movie. Human detection can route the opening frame through Seedream for animation styling. If the cloud opening fails, the workflow can continue with a local edit.

Cloud model capabilities and content policies still apply. Animation styling sends the chosen image to Seedream; it is a creative step, not a guarantee of anonymization or model acceptance.

## Architecture

```mermaid
flowchart LR
    subgraph Device["iPhone · local processing"]
        Library["PhotoKit library"]
        Index["Metadata · Vision · OCR"]
        Search["Search & cleanup candidates"]
        Memory["Local JSON memories"]
        Composer["AVFoundation + CoreImage"]
        Preview["Poster / movie preview"]
        Library --> Index --> Search
        Library --> Composer
        Memory --> Search
        Composer --> Preview
    end

    subgraph Cloud["Volcengine Ark · user-configured models"]
        Doubao["Understanding & curation"]
        Seedream["Image styling"]
        Seedance["AI video opening + optional audio"]
        Doubao --> Seedream --> Seedance
    end

    Library -->|"Selected resized images / video frames"| Doubao
    Seedance -->|"Downloaded opening"| Composer
    Doubao -->|"Titles, tags & stories"| Memory
```

**Local work comes first.** Library indexing, image matching, OCR, cleanup analysis, memory storage, and composition run on-device. Cloud search parsing uses text; understanding and creative requests send the chosen images or video frames. Some PhotoKit reads can also download iCloud-only media.

<details>
<summary><strong>Code map and current limits</strong></summary>

| Module | Responsibility |
| --- | --- |
| [PhotoLibraryService](./MyApp/PhotoLibraryService.swift) | Permissions, library access, thumbnails, and change handling. |
| [PhotoMetadataIndex](./MyApp/PhotoMetadataIndex.swift) | Local time, favorite, screenshot, burst, and size metadata. |
| [PhotoAgentView](./MyApp/PhotoAgentView.swift) | Vision / OCR indexing and natural-language search. |
| [PhotoQualityAnalyzer](./MyApp/PhotoQualityAnalyzer.swift) | Image quality and similarity analysis. |
| [PhotoAIMemoryStore](./MyApp/PhotoAIMemoryStore.swift) | JSON-backed AI results and memory search. |
| [ArkAIService](./MyApp/ArkAIService.swift) | Understanding, curation, Seedream, and Seedance requests. |
| [LocalMovieComposer](./MyApp/LocalMovieComposer.swift) | Local image/video rendering, audio looping, and MP4 export. |
| [AIMemoryGalleryView](./MyApp/AIMemoryGalleryView.swift) | Daily curation, poster studio, movie preview, and linked saving. |

The current prototype prioritizes the latest **1,000** assets for visual indexing, shows up to **36** visual-search results, and scans the latest **300 photos** in Smart Checkup. These are implementation limits, not accuracy or speed benchmarks.

Cleanup candidates need human review. Retention protection, scan accounting, audio/video export stability, and task recovery remain areas of active work.

</details>

## Quick start

**Current project requirements:** iOS **26.0+**, macOS, and an Xcode version that supports the repository's `project.xcproj` format. The verified build environment is **Xcode 27.3**.

```bash
git clone https://github.com/wangmenglongpre-boop/wml-photo.git
cd wml-photo
open wml_photos_test.xcodeproj
```

1. Select the **`wml-photo`** scheme and your iPhone.
2. In **Signing & Capabilities**, choose your own development Team and a suitable Bundle Identifier.
3. Press **Cmd + R**, then grant Photo Library access.
4. Try the local library, indexing, and cleanup flows.
5. For cloud features, open a photo → **AI Studio → Model Settings (模型配置)** and enter your own Ark API Key and supported understanding/image/video models or endpoints.

Model support for `generate_audio` varies. The final movie uses AI BGM only when the generated opening actually contains an audio track.

<details>
<summary><strong>Build without device signing</strong></summary>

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

The committed project uses `SWIFT_VERSION = 5.0` with approachable concurrency and default MainActor isolation. A newer Xcode does not automatically make it a Swift 6 strict-concurrency project.

</details>

## Project layout

```text
wml-photo/
├── README.md                         # English
├── README-CN.md                      # 简体中文
├── assets/readme/                    # Product concepts and cover
├── wml_photos_test.xcodeproj/         # Existing Xcode project
└── MyApp/                            # SwiftUI, PhotoKit, Vision and AI code
    └── Assets.xcassets/              # App icon and runtime assets
```

The showcase images live in `assets/readme/`; they do not increase the app bundle size. The existing Xcode project and Swift file references are preserved.

## Where this goes next

- [ ] Measure cloud generation, material loading, rendering, audio writing, and export separately.
- [ ] Make audio/video export reliable under backpressure and cancellation.
- [ ] Preserve source-video speech and ambient sound with BGM ducking.
- [ ] Strengthen cleanup protection, skipped-asset accounting, and permission changes.
- [ ] Move credentials out of AppStorage and add durable cloud task recovery.
- [ ] Add an editable cross-day picker for custom memory movies.

The repository is a personal development prototype. Library access and Smart Checkup have had an initial device check; complete creative workflows and performance still need device validation.

## Data and model settings

The app currently connects directly to your configured Ark endpoint. API Key and model settings are stored on-device with AppStorage / UserDefaults; a backend credential gateway is not implemented yet.

Uploaded images are resized and redrawn to avoid forwarding the original EXIF/GPS metadata. Visible people, text, and scene content can still be transmitted for selected cloud tasks. Review the chosen media and your provider's terms before generating. Keep personal credentials out of commits.

## Build with us

Useful contributions include export profiling, reliable audio/video scheduling, PhotoKit permission coverage, better search examples, and clear device test results.

[Open an issue](https://github.com/wangmenglongpre-boop/wml-photo/issues) · [Propose a pull request](https://github.com/wangmenglongpre-boop/wml-photo/pulls) · [Star the project](https://github.com/wangmenglongpre-boop/wml-photo/stargazers)
