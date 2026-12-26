# VocalDesk

macOS 15 及以上的多轨录音工作台，使用 SwiftUI、AppKit 和 VocalDeskCore。构建需要 Swift 6 和 macOS 15 或更新版本的 SDK。

## 构建和使用

```sh
./scripts/build-app.sh
open dist/VocalDesk.app
```

默认生成 Release 包，使用 `--debug` 可构建调试版，使用 `--version 0.4.0` 可指定版本号，使用 `--out 路径.app` 可指定输出位置。脚本优先使用 `VOCALDESK_CODESIGN_ID` 指定的身份，其次查找钥匙串中的 `VocalDesk Local Dev`，最后使用临时签名。请从应用包启动录音，麦克风权限说明和工程文件关联都在包内。

首次打开临时签名（ad-hoc）的应用时，如果 macOS 提示无法验证开发者，请先确认下载来源可信，再前往“系统设置 → 隐私与安全性”，在 VocalDesk 提示旁点按[“仍要打开”（Open Anyway）](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)。

新工程默认选中“伴奏”方便导入，“人声 1”已准备录音。将文件拖到时间线可指定落点，拖到轨道标题则从播放头插入。点击顶栏“录制”或轨道上的录音按钮开始录音，停止后返回本次录音起点。预备拍只用于录音。

| 操作 | 快捷键 |
| --- | --- |
| 新建、打开、保存、另存为 | Cmd+N、Cmd+O、Cmd+S、Shift+Cmd+S |
| 导入、录制、导出混音 | Cmd+I、Cmd+R、Cmd+E |
| 播放或暂停 | 空格 |
| 在播放头剪切选中片段、合并所选轨道的所有片段 | Cmd+B、Cmd+J |
| 删除片段、撤销、重做 | Delete、Cmd+Z、Shift+Cmd+Z |
| 放大、缩小时间线 | Cmd++、Cmd+- |

拖动片段两端可裁剪。按住 Option 可临时关闭节拍和播放头吸附。回环校准需要将输出接回输入，测量后可将延迟应用到轨道并记住设备组合。

## 轨道效果与导出

点击轨道上的 FX，选择原声干声、KTV 模式、录音棚模式或浴室模式。可以边播放边调节，修改过的预设会显示“已修改”，点击“还原”恢复原预设。每次拖动可以单独撤销。

- 混响的干湿比控制原声和反射声的比例。空间感从小房间过渡到大教堂，预延迟和明亮度只改变湿声。
- EQ 横轴为 20 Hz 到 20 kHz 的对数频率，纵轴为 ±12 dB。拖动控制点会启用对应频段。高通的纵向拖动调整截止点增益和对应的 Q 值。曲线按 [Audio EQ Cookbook](https://www.w3.org/TR/audio-eq-cookbook/) 计算，实际滤波由 Apple 音频单元执行。
- 压缩余量越小，压缩越强。噪声门按左右声道中更响的一侧联动开合。轨道音量和声像作用于效果处理后的信号，调低推子不会改变噪声门或压缩器的触发时机。导入旧工程时，原压缩比按 0 dBFS 输入下的阈上幅度折算成余量。
- 导出时可选 WAV 无损（32 位浮点）或 M4A 分享版（AAC，256 kbps），均为 48 kHz 立体声。可听轨道启用混响且干湿比大于零时，默认保留尾音直到左右声道峰值连续两块低于 −90 dBFS，最长 8 秒，最后 10 ms 淡出。

## 验证

在项目根目录执行以下命令。测试使用临时目录和合成音频，不请求麦克风权限。

```sh
swift test
swift run VocalDeskAuditCLI
./scripts/build-app.sh --release
./scripts/verify-clean.sh dist/VocalDesk.app
```

发布前，`verify-clean.sh` 会检查应用包的符号、字符串和权限说明。推送 `v0.4.0` 这类标签后，GitHub Actions 会运行测试，将去掉 `v` 的版本号写入应用包，通过检查后将 Apple 芯片版 ZIP 发布到 GitHub Releases。手动运行工作流时，ZIP 仅保存在该次运行的 Artifacts 中。

音频审计从 44.1 kHz 单声道正弦波和 48 kHz 立体声脉冲生成 WAV，核对缓存、采样对齐和交叉淡化。最后把 AVAudioEngine 离线导出的 Float32 WAV 读回来，与按 257 帧分块计算的参考混音逐样本相减。只有双声道残差 RMS 低于 −90 dBFS 且其余检查全部通过，进程才返回 0。

## 接入音频核心

1. 用 `AudioImporter.importAudio(from:into:)` 把素材导入工程的 Audio 目录。保留返回的 `asset` 和 `waveform`，用 `asset.id` 索引 `buffer`。重新打开工程时用 `readCache(at:)` 恢复缓存样本。
2. 所有片段区间均为 48 kHz 帧，左闭右开。负的 `latencyOffsetMs` 把轨道往前移。声像采用立体声平衡，居中时左右声道都保持原增益。
3. 在音频回调外创建 `RenderSnapshot(project:sources:)`。用 `AudioGraphController` 播放并读取电平和播放帧。片段编辑后用 `replaceSnapshot(_:)` 更新。轨道布局不变时复用音频图，推子或效果可以通过 `updateMixer` 实时更新。
4. 宿主应用配置 `NSMicrophoneUsageDescription` 并获得录音授权后，可在播放期间用 `MicRecorder` 录制独立的 WAV 或 CAF。`baselineLatencyFrames` 是往返延迟的估计值。可将 `compensationMs` 用作轨道初始偏移，避免又在片段起点扣除相同延迟。设备实测偏差仍需按录音链路校准。
5. `OfflineExporter.export(snapshot:to:format:tailFrames:)` 使用与播放相同的图。格式可由扩展名推断。`bounceTrack` 默认渲染单轨效果，保留偏移、声像和音量供后续调整。工作台的“合并轨道片段”传入 `includeEffects: false`，避免在原轨重复施加效果。

完整测试和审计需要能访问 macOS 系统音频组件。组件不可用时，离线导出会抛出 `audioComponentsUnavailable`，审计保留失败状态。单独运行工作台测试可用 `swift test --filter WorkspaceTests`。
