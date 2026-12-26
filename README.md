# VocalDesk P0

SwiftPM 音频核心、命令行审计和 Swift Testing 测试。目标系统为 macOS 15 及以上，开发环境使用 Swift 6.4.4 Command Line Tools。默认构建只包含三个公开目标。

## 验证

在项目根目录执行以下命令。测试使用临时目录和合成音频，不请求麦克风权限。

```sh
swift test
swift run VocalDeskAuditCLI
```

审计从 44.1 kHz 单声道正弦波和 48 kHz 立体声脉冲生成 WAV，核对缓存、采样对齐和交叉淡化。最后把 AVAudioEngine 离线导出的 Float32 WAV 读回来，与按 257 帧分块计算的参考混音逐样本相减。只有双声道残差 RMS 低于 −90 dBFS 且其余检查全部通过，进程才返回 0。

## 接入音频核心

1. 用 `AudioImporter.importAudio(from:into:)` 把素材导入工程的 Audio 目录。保留返回的 `asset` 和 `waveform`，用 `asset.id` 索引 `buffer`。重新打开工程时用 `readCache(at:)` 恢复缓存样本。
2. 所有片段区间均为 48 kHz 帧，左闭右开。负的 `latencyOffsetMs` 把轨道往前移。声像采用立体声平衡，居中时左右声道都保持原增益。
3. 在音频回调外创建 `RenderSnapshot(project:sources:)`。用 `AudioGraphController` 播放并读取电平和播放帧。片段编辑后用 `replaceSnapshot(_:)` 更新，增加或移除轨道、改变混响时会重建音频图。
4. 宿主应用配置 `NSMicrophoneUsageDescription` 并获得录音授权后，可在播放期间用 `MicRecorder` 录制独立的 WAV 或 CAF。`baselineLatencyFrames` 是往返延迟的估计值。可将 `compensationMs` 用作轨道初始偏移，避免又在片段起点扣除相同延迟。设备实测偏差仍需按录音链路校准。
5. `OfflineExporter.export(snapshot:to:tailFrames:)` 使用与播放相同的图。混响默认关闭，启用后默认多渲染两秒。EQ、压缩器和门限在 P0 只保存参数。`bounceTrack` 合并片段和片段淡化，保留原轨的偏移、声像、音量和效果设置。

测试和审计需要能访问 macOS 系统音频组件。组件不可用时，离线导出会抛出 `audioComponentsUnavailable`，审计保留失败状态。
