import SwiftUI
import VocalDeskCore

struct VideoCoverExportSheet: View {
    let model: WorkspaceViewModel
    @Bindable var draft: VideoCoverDraft
    @FocusState private var focusedScreen: UUID?

    var body: some View {
        VStack(spacing: Studio.gap) {
            HStack(alignment: .top, spacing: Studio.gap) {
                coverControls.frame(width: 390)
                timeline
            }
            Hairline()
            footer
        }
        .padding(.horizontal, 24).padding(.vertical, 22)
        .frame(width: 920, height: 620)
        .background(Studio.canvas, in: Studio.panel)
        .overlay { Studio.panel.strokeBorder(Studio.edge, lineWidth: 0.5).allowsHitTesting(false) }
        .font(Studio.body).foregroundStyle(Studio.ink).tint(Studio.blue)
        .textFieldStyle(.plain)
        .disabled(model.panels.isPresenting)
    }

    private var coverControls: some View {
        let ratio = draft.config.aspectRatio
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("字幕封面视频").font(.system(size: 21, weight: .semibold))
                Spacer()
                Text(verbatim: "\(ratio.pixelWidth) × \(ratio.pixelHeight)")
                    .monospacedDigit().foregroundStyle(Studio.secondary)
            }

            CoverPreview(draft: draft)
                .frame(width: 390, height: 390 * 9 / 16)
                .background(Studio.mist, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            VStack(spacing: 9) {
                pills("画面比例", VideoAspectRatio.allCases, selection: $draft.config.aspectRatio, name: \.displayName)
                pills("封面背景", VideoBackgroundStyle.allCases, selection: $draft.backgroundStyle, name: \.displayName)
                    .disabled(draft.loading)
                pills("字幕字体", SubtitleFontStyle.allCases, selection: $draft.fontStyle, name: \.displayName)
            }

            VStack(spacing: 6) {
                HStack(spacing: 14) {
                    field("歌名", text: $draft.title, placeholder: "输入歌名")
                    Hairline(vertical: true).frame(height: 18)
                    field("艺人", text: $draft.config.subtitle, placeholder: "可选")
                }
                .padding(.horizontal, 6).frame(height: 36)
                Hairline()
                HStack(spacing: 10) {
                    if draft.backgroundStyle != .luminousFlow {
                        mediaPicker
                        Spacer(minLength: 0)
                    }
                    Text("封面压暗").foregroundStyle(Studio.secondary)
                    Slider(value: $draft.config.backdropDimming, in: VideoCoverConfig.dimmingRange)
                        .controlSize(.small).accessibilityLabel("封面压暗")
                        .frame(minWidth: 76)
                    Text(draft.config.backdropDimming, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit().frame(width: 36, alignment: .trailing)
                }
                .padding(.trailing, 6).frame(height: 36)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func pills<Option: Hashable>(_ label: String, _ options: [Option], selection: Binding<Option>,
                                          name: KeyPath<Option, String>) -> some View {
        HStack(spacing: 10) {
            Text(label).foregroundStyle(Studio.secondary).frame(width: 54)
            HStack(spacing: 1) {
                ForEach(options, id: \.self) { option in
                    let active = selection.wrappedValue == option
                    Button { selection.wrappedValue = option } label: {
                        Text(option[keyPath: name]).fontWeight(.medium).monospacedDigit()
                            .lineLimit(1).frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(StudioButtonStyle(accent: active ? .primary : nil))
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(3).background(Studio.mist, in: Capsule())
        }
    }

    private var mediaPicker: some View {
        let video = draft.backgroundStyle == .customVideo
        let url = video ? draft.backgroundVideoURL : draft.config.coverImageURL
        let title = video ? "选择背景视频…" : (draft.backgroundStyle == .vinyl ? "选择唱片封面图…" : "选择背景图片…")
        return HStack(spacing: 0) {
            Button {
                if video { draft.chooseBackgroundVideo(using: model.panels) }
                else { draft.chooseCover(using: model.panels) }
            } label: {
                Label(draft.loading ? "正在读取…" : title, systemImage: video ? "film" : "photo")
                    .fontWeight(.medium).padding(.horizontal, 6).frame(height: 32)
            }
            .buttonStyle(StudioButtonStyle(ink: Studio.blue))
            if let url {
                let clear = video ? "清除视频" : "清除封面"
                Button {
                    if video { draft.clearBackgroundVideo() } else { draft.clearCover() }
                } label: {
                    Image(systemName: "xmark.circle").frame(width: 28, height: 30)
                }
                .buttonStyle(StudioButtonStyle(ink: Studio.secondary))
                .accessibilityLabel(clear).studioTooltip("\(clear) · \(url.lastPathComponent)")
            }
        }
        .fixedSize().disabled(draft.loading)
    }

    private func field(_ name: String, text: Binding<String>, placeholder: String) -> some View {
        HStack(spacing: 10) {
            Text(name).foregroundStyle(Studio.secondary)
            TextField(placeholder, text: text)
                .font(.system(size: 15)).lineLimit(1).accessibilityLabel(name)
        }
        .frame(maxWidth: .infinity)
    }

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("分屏字幕与持续时间").font(Studio.title)
                Spacer(minLength: 4)
                Button { draft.fitToAudio() } label: {
                    Text("按音频自动重排").padding(.horizontal, 8).frame(height: 32)
                }
                .buttonStyle(StudioButtonStyle(ink: Studio.blue))
                .disabled(draft.config.screens.isEmpty)
                .studioTooltip("保留前奏和字幕内容，按每行字数重新分配时间")
                Button { draft.insertScreen() } label: {
                    Label("添加一屏", systemImage: "plus").padding(.horizontal, 8).frame(height: 32)
                }
                .buttonStyle(StudioButtonStyle(ink: Studio.blue))
                .studioTooltip("在选中字幕后添加一屏，平分这段时间")
            }
            .padding(.top, 12).padding(.horizontal, 18)

            Text("共 \(draft.config.screens.count) 屏 · 总计 \(seconds(draft.timelineEnd)) / 音频 \(seconds(draft.audioDuration))")
                .foregroundStyle(Studio.secondary).monospacedDigit()
                .padding(.horizontal, 18).padding(.bottom, 14)
            Hairline().padding(.horizontal, 18)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach($draft.config.screens) { $screen in
                            screenRow($screen)
                                .id(screen.id)
                        }
                    }
                    .padding(8)
                }
                .scrollIndicators(.hidden)
                .overlay {
                    if draft.config.screens.isEmpty {
                        Text("添加一屏开始编辑，或仅导出封面和混音。").foregroundStyle(Studio.secondary)
                    }
                }
                .onChange(of: draft.config.screens.count) { old, new in
                    if new > old, let id = draft.selectedID {
                        scroll.scrollTo(id, anchor: .center)
                        focusedScreen = id
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Studio.mist, in: Studio.panel)
        .clipShape(Studio.panel)
        .onChange(of: focusedScreen) { _, id in
            if let id { draft.selectedID = id }
        }
        .onChange(of: draft.selectedID) { _, id in
            if focusedScreen != id { focusedScreen = nil }
        }
    }

    private func screenRow(_ binding: Binding<SubtitleScreen>) -> some View {
        let screen = binding.wrappedValue
        let selected = draft.selectedID == screen.id
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                TextField("输入本屏字幕", text: binding.text, axis: .vertical)
                    .font(.system(size: 15, weight: selected ? .medium : .regular))
                    .lineLimit(1...3)
                    .focused($focusedScreen, equals: screen.id)
                    .accessibilityLabel("字幕 \(timecode(screen.startSec))")
                Button {
                    if focusedScreen == screen.id { focusedScreen = nil }
                    draft.removeScreen(screen.id)
                } label: {
                    Image(systemName: "trash").frame(width: 28, height: 28)
                }
                .buttonStyle(StudioButtonStyle(ink: Studio.secondary))
                .accessibilityLabel("删除本屏").studioTooltip("删除本屏")
            }
            HStack(spacing: 2) {
                Text("\(timecode(screen.startSec)) – \(timecode(screen.endSec))")
                    .foregroundStyle(selected ? Studio.blue : Studio.secondary)
                Spacer(minLength: 4)
                adjustButton(-0.5, screen)
                adjustButton(-0.1, screen)
                Text(seconds(screen.durationSec)).fontWeight(.semibold)
                    .frame(minWidth: 52)
                adjustButton(0.1, screen)
                adjustButton(0.5, screen)
            }
            .monospacedDigit().lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Studio.blue.opacity(selected ? 0.12 : 0),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { draft.selectedID = screen.id }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func adjustButton(_ delta: Double, _ screen: SubtitleScreen) -> some View {
        Button { draft.adjust(screen, by: delta) } label: {
            Text((delta < 0 ? "−" : "+") + seconds(abs(delta))).frame(width: 48, height: 27)
        }
        .buttonStyle(StudioButtonStyle(ink: Studio.blue))
        .disabled(delta < 0 && screen.durationSec <= 0.4)
        .accessibilityLabel((delta < 0 ? "缩短" : "延长") + seconds(abs(delta)))
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let error = draft.error {
                Text(error).foregroundStyle(Studio.recordSignal).lineLimit(2)
            } else if draft.backgroundStyle == .customVideo && draft.backgroundVideoURL == nil {
                Text("请先选择背景视频。成片只使用工程混音。").foregroundStyle(Studio.secondary)
            } else if draft.timelineEnd > draft.audioDuration + 0.05 {
                Text("超出音频时长的字幕会被截断。").foregroundStyle(Studio.vocal)
            } else if draft.backgroundStyle == .customVideo {
                Text("背景视频仅取画面，成片声音来自工程混音。").foregroundStyle(Studio.secondary)
            } else {
                Text("H.264 · 24 fps   /   AAC · 48 kHz · 立体声")
                    .monospacedDigit().foregroundStyle(Studio.secondary)
            }
            Spacer(minLength: 4)
            Button { model.videoCoverEditor = nil } label: {
                Text("取消").padding(.horizontal, 18).frame(height: 40)
            }
            .buttonStyle(StudioButtonStyle()).keyboardShortcut(.cancelAction)
            Button(action: model.chooseVideoDestination) {
                Text("选择位置并导出 MP4").font(Studio.title)
                    .padding(.horizontal, 22).frame(height: 42)
            }
            .buttonStyle(StudioButtonStyle(accent: .primary)).disabled(!draft.canExport)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func seconds(_ time: Double) -> String { String(format: "%.1fs", time) }

    private func timecode(_ time: Double) -> String {
        let ticks = Int((time * 10).rounded())
        return String(format: "%02d:%02d.%d", ticks / 600, ticks / 10 % 60, ticks % 10)
    }
}

private struct CoverPreview: View {
    let draft: VideoCoverDraft
    @ViewState private var frame: CGImage?
    @ViewState private var epoch = ProcessInfo.processInfo.systemUptime
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    private struct Content: Equatable {
        let ratio: VideoAspectRatio
        let background: VideoBackgroundStyle
        let font: SubtitleFontStyle
        let animate: Bool
        let imageID: ObjectIdentifier?
        let title, artist, text: String
        let singleScreen: Bool
        let dimming: Double
    }

    var body: some View {
        let config = draft.config
        let image = draft.previewImage
        let animate = config.backgroundStyle.isAnimated && !reduceMotion && phase == .active
        let content = Content(ratio: config.aspectRatio, background: config.backgroundStyle, font: config.fontStyle,
                              animate: animate, imageID: image.map(ObjectIdentifier.init),
                              title: config.title, artist: config.subtitle, text: draft.selectedText,
                              singleScreen: config.screens.count == 1, dimming: config.backdropDimming)
        ZStack {
            if let frame {
                Image(decorative: frame, scale: 1)
                    .resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("视频预览，\(content.title)，\(content.text)，\(content.artist)")
        .task(id: content) {
            let preview = PreviewFrames()
            do {
                repeat {
                    let time = animate ? ProcessInfo.processInfo.systemUptime - epoch : 0
                    let next = try await preview.render(config: config, image: image, text: content.text, time: time)
                    try Task.checkCancellation()
                    frame = next
                    guard animate else { return }
                    try await Task.sleep(for: .milliseconds(50))
                } while !Task.isCancelled
            } catch {
                if !Task.isCancelled { draft.error = error.localizedDescription }
            }
        }
    }
}

/// A single producer per edit. A slow frame cannot enqueue a backlog of work on the main actor.
private actor PreviewFrames {
    private var renderer: VideoCoverRenderer?

    func render(config: VideoCoverConfig, image: CGImage?, text: String, time: Double) throws -> CGImage {
        try Task.checkCancellation()
        let scene = try renderer ?? VideoCoverRenderer(preview: config, image: image)
        renderer = scene
        return try scene.previewFrame(text: text, time: time)
    }
}
