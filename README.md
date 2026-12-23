<div align="center">

# wml-photo

**Local-First iOS AI Photo Manager & 1080P Hybrid Video Director**

*On-device Vision deduplication · Zero-upload semantic search · Hybrid AI movies that gracefully handle real-person video filters*

[English](./README.md) · [简体中文](./README_CN.md)

[![iOS](https://img.shields.io/badge/iOS-17.0%2B-blue?logo=apple)](https://developer.apple.com/ios/)
[![Swift](https://img.shields.io/badge/Swift-6%20Concurrency-orange?logo=swift)](https://swift.org/)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](./LICENSE)
[![PRs Welcome](https://img.shields.io/badge/PRs-welcome-brightgreen.svg)](https://github.com/wangmenglongpre-boop/wml-photo/pulls)

<!--
Once you add clean demo media under ./assets/ (no real faces, notifications, or private info), uncomment below:
<video src="./assets/demo.mp4" controls autoplay loop muted width="320"></video>
![wml-photo Demo](./assets/demo.gif)
-->

</div>

---

## Overview

Most AI photo apps expect you to upload your entire camera roll to the cloud — and most image-to-video APIs reject everyday family photos because of real-person content filters.

**wml-photo** solves both through an **Edge-Cloud Hybrid** architecture:

* **Zero-upload search & cleanup**: Library indexing, similarity clustering, quality scoring, and OCR run 100% locally on your iPhone. For natural-language search, the cloud LLM receives *only your text query* to parse dates and synonyms.
* **"2+1" Hybrid Director**: When a daily memory cluster contains people, offline Vision detectors route the opening frame through **Seedream** for 2D anime stylization before sending it to **Seedance** for an audio-visual intro, then stitch your *untouched* real photos and videos locally in 1080P. If cloud filters still reject the frame, it seamlessly falls back to a pure local Ken Burns movie.
* **Fast, Swift 6-safe local rendering**: `LocalMovieComposer` combines 1/4-res cached blurred backgrounds, `autoreleasepool` streaming video decoding, and interleaved AAC audio writes without Swift 6 actor-isolation warnings.

## Offline vs. Cloud Capabilities

| Feature | Runs Offline (No API Key) | Optional Cloud AI (Ark API) |
| --- | :---: | :---: |
| Smart Checkup (blur, dark/overexposed, screenshots) | Yes | — |
| Similarity clustering & best-shot selection (`VNFeaturePrint`) | Yes | — |
| Metadata indexing & local OCR matching | Yes | — |
| Local AI Memory Gallery & JSON sandbox cache | Yes | — |
| Natural-language search parsing (text-only intent) | — | Doubao Vision |
| Single photo / multi-frame video understanding | — | Doubao Vision |
| Magazine poster studio (`ImageRenderer`) | Yes (layout) | Seedream (style upgrade) |
| 1080P memory movie (`LocalMovieComposer`) | Yes (Ken Burns fallback) | Seedream + Seedance (`generate_audio: true`) |

<!--
## Screenshots

| AI Memory Gallery & Studio | Zero-Upload Semantic Search | Similarity Deduplication |
| :---: | :---: | :---: |
| ![Studio](./assets/screenshot-studio.png) | ![Search](./assets/screenshot-search.png) | ![Dedup](./assets/screenshot-dedup.png) |
-->

## Architecture

```text
┌─────────────────────────────────────────────────────────────────────────┐
│                    iPhone Edge (100% Offline & Local)                   │
│  • PhotoKit metadata index     • Apple Vision classification & OCR      │
│  • Face + Human dual detection • VNFeaturePrint similarity cleanup      │
│  • Local EXIF / GPS stripping  • AVFoundation + CoreImage 1080P composer│
└────────────────────────────────────┬────────────────────────────────────┘
                                     │ Sanitized JPEG OR text query only
                                     ▼
┌─────────────────────────────────────────────────────────────────────────┐
│                 Volcengine Ark API (User-Supplied Keys)                 │
│  • Doubao Vision   → Understanding, query parsing & moment curation     │
│  • Doubao Seedream → Photo edits, poster styling & anime conversion     │
│  • Doubao Seedance → Audio-visual opening + matched BGM/SFX generation  │
└─────────────────────────────────────────────────────────────────────────┘
```

### Engineering Highlights

* **Dual offline human detection**: Runs both `VNDetectFaceRectanglesRequest` and `VNDetectHumanRectanglesRequest` to catch side profiles, distant figures, and silhouettes that frontal face detection misses.
* **Privacy-first image preparation**: Any image sent to a cloud model is first redrawn through `UIGraphicsImageRenderer` to strip EXIF/GPS metadata and downscaled locally.
* **Interleaved audio-video export**: Extracts PCM audio from Seedance's opening clip, applies a 0.35s crossfade loop with fade-in/fade-out, interleaves AAC audio chunks every 4 video frames in `AVAssetWriter` via a stateless value-type `InterleavedAudioStreamer`, and sets `.playback` `AVAudioSession` so audio plays even when the silent switch is on.
* **Reduced cloud latency**: `generateHybridMemoryVideo` reuses the video/audio prompt produced during moment curation rather than making a redundant vision-rewrite call, and polls generation tasks every 2 seconds.
* **Swift 6 concurrency & modern AVFoundation**: Built cleanly under Swift 6 default `MainActor` isolation (`nonisolated` value-type streaming) using async `loadTracks(withMediaType:)` and `AVVideoComposition.videoComposition(withPropertiesOf:)`.

## Project Structure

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
    ├── MyApp.swift                  # App entry point
    ├── ContentView.swift            # Home dashboard & navigation routing
    ├── Assets.xcassets/             # App icon & asset catalog
    ├── PhotoLibraryService.swift    # PhotoKit permissions & library coordination
    ├── PhotoMetadataIndex.swift     # Fast local metadata index
    ├── PhotoAIMemoryStore.swift     # Sandbox JSON memory store & weighted search
    ├── PhotoQualityAnalyzer.swift   # Blur, brightness & screenshot scoring
    ├── PhotoThumbnailLoader.swift   # Cached thumbnail loader
    ├── ArkAIService.swift           # Volcengine Ark client (Vision / Seedream / Seedance)
    ├── LocalMovieComposer.swift     # 1080P interleaved AVFoundation + CoreImage composer
    ├── PhotoDetailAIView.swift      # Single photo/video AI studio
    ├── PhotoAgentView.swift         # Zero-upload semantic search & multi-photo writer
    ├── AIMemoryGalleryView.swift    # AI Memory Gallery & Daily Moment Studio
    ├── QualityCleanupView.swift     # Smart Checkup cleanup UI
    └── SimilarPhotoFinderView.swift # Similar photo clustering & best-shot UI
```

## Quick Start

1. **Requirements**: macOS, Xcode with Swift 6 support, and an iOS physical device with Photo Library permission (check the deployment target in `wml_photos_test.xcodeproj`; iOS 17.0+ recommended).
2. **Clone & open**:
   ```bash
   git clone [https://github.com/wangmenglongpre-boop/wml-photo.git](https://github.com/wangmenglongpre-boop/wml-photo.git)
   cd wml-photo
   open wml_photos_test.xcodeproj
   ```
3. **Configure signing**: Select `wml_photos_test` → `TARGETS` → `Signing & Capabilities`, enable **Automatically manage signing**, select your Apple ID Team, and set a unique **Bundle Identifier**.
   * *Note*: Personal (free) Apple accounts expire every **7 days**; reconnect and press `Cmd + R` to renew (do **not** delete the app first if you want to keep local memories and settings). On first run, trust your developer profile under **Settings → General → VPN & Device Management**.
4. **Configure optional cloud AI**: Launch the app (`Cmd + R`), open any photo → **AI Studio** → top-right **Model Settings (模型配置)**, and fill in your Volcengine Ark `API Key` plus endpoint IDs (use `doubao-seedance-1-5-pro` or `2-0` series for automatic audio generation).

## Roadmap

- [ ] Move API key storage from `@AppStorage` (`UserDefaults`) to iOS **Keychain**
- [ ] Audio ducking to preserve original speech/ambient sound in real video clips alongside AI BGM
- [ ] Cross-day custom photo/video picker entry point for the Moment Studio
- [ ] Support generic OpenAI-compatible Vision API endpoints
- [ ] Rename internal Xcode project/folder from `wml_photos_test` to `wml-photo`

## Privacy, Disclaimer & Third-Party Services

* **Bring your own keys**: No API keys or cloud endpoints are bundled in this repository. Any API usage fees, rate limits, and content policies are governed by your own **Volcengine Ark** account agreement.
* **No author-hosted backend**: All local operations happen on-device; cloud requests go directly from your iPhone to the endpoint URL you configure.
* **Destructive actions**: Smart Checkup and deduplication only move selected items to the system **Recently Deleted** album and never bypass iOS confirmation prompts.

## Contributing & Security

* See [CONTRIBUTING.md](./CONTRIBUTING.md) before opening a pull request.
* To report security or privacy concerns, see [SECURITY.md](./SECURITY.md).

## License

Released under the [MIT License](./LICENSE) © 2026 `wangmenglongpre-boop`.
