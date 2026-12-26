# VocalDesk P2

macOS 15 及以上的多轨录音工作台，使用 SwiftUI、AppKit 和 VocalDeskCore。开发环境为 Swift 6.4.4 Command Line Tools。

## 构建和使用

```sh
./scripts/build-app.sh
open dist/VocalDesk.app
```

默认生成 Release 包，也可传入 `--debug`。脚本优先使用 `VOCALDESK_CODESIGN_ID` 指定的身份，其次查找钥匙串中的 `VocalDesk Local Dev`，最后使用临时签名。请从应用包启动录音，麦克风权限说明和工程文件关联都在包内。

新工程默认选中“伴奏”方便导入，“人声 1”已准备录音。将文件拖到时间线可指定落点，拖到轨道标题则从播放头插入。点击顶栏“录制”或轨道上的录音按钮开始录音，停止后返回本次录音起点。预备拍只用于录音。

| 操作 | 快捷键 |
| --- | --- |
| 新建、打开、保存、另存为 | Cmd+N、Cmd+O、Cmd+S、Shift+Cmd+S |
| 导入、录制、导出 WAV | Cmd+I、Cmd+R、Cmd+E |
| 播放或暂停 | 空格 |
| 在播放头剪切选中片段、合并所选轨道的所有片段 | Cmd+B、Cmd+J |
| 删除片段、撤销、重做 | Delete、Cmd+Z、Shift+Cmd+Z |
| 放大、缩小时间线 | Cmd++、Cmd+- |

拖动片段两端可裁剪。按住 Option 可临时关闭节拍和播放头吸附。回环校准需要将输出接回输入，测量后可将延迟应用到轨道并记住设备组合。右侧效果面板只显示当前预设。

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

完整测试和审计需要能访问 macOS 系统音频组件。组件不可用时，离线导出会抛出 `audioComponentsUnavailable`，审计保留失败状态。单独运行工作台测试可用 `swift test --filter WorkspaceTests`。
