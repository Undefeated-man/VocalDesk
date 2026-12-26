import AppKit
import SwiftUI
import VocalDeskCore

struct LyricsBarView: View {
    let model: WorkspaceViewModel

    private var doc: LyricsDocument { model.project.lyrics ?? LyricsDocument() }
    private var lineDuration: TimeInterval {
        let index = model.lyricIndex
        if doc.syncWithTimestamps, doc.autoScrollEnabled,
           doc.lines.indices.contains(index), doc.lines.indices.contains(index + 1),
           let start = doc.lines[index].timestampSec, let end = doc.lines[index + 1].timestampSec, end > start {
            return min(3600, end - start)
        }
        return doc.estimatedDuration(forLineAt: index)
    }

    private var previousLineText: String {
        guard !doc.lines.isEmpty else { return "" }
        let prev = model.lyricIndex - 1
        return prev >= 0 && prev < doc.lines.count ? doc.lines[prev].text : ""
    }
    private var currentLineText: String {
        guard !doc.lines.isEmpty else { return "暂无歌词 — 点击右侧「编辑 / 导入」粘贴歌词或导入 QQ 音乐 .lrc" }
        let idx = min(max(0, model.lyricIndex), doc.lines.count - 1)
        return doc.lines[idx].text
    }
    private var nextLineText: String {
        guard !doc.lines.isEmpty else { return "自动按每句字数估算滚词速度，也可按键盘 ← / → 手动翻页" }
        let next = model.lyricIndex + 1
        return next < doc.lines.count ? doc.lines[next].text : "— 歌词结束 —"
    }

    var body: some View {
        HStack(spacing: 16) {
            // Centered block with left-aligned 3-line lyrics (prev / current / next)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 4) {
                    Text(previousLineText.isEmpty ? " " : previousLineText)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(Studio.secondary.opacity(0.62))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    ScrollingCurrentLyric(
                        text: currentLineText,
                        isPlaceholder: doc.lines.isEmpty,
                        lineIndex: model.lyricIndex,
                        isPlaying: model.playing && model.countdown == nil,
                        estimatedLineDuration: lineDuration
                    )
                    Text(nextLineText)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(Studio.secondary.opacity(0.88))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .animation(.easeOut(duration: 0.16), value: model.lyricIndex)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: 6) {
                if !doc.lines.isEmpty {
                    Text("\(min(model.lyricIndex + 1, doc.lines.count))/\(doc.lines.count)")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Studio.secondary)
                        .padding(.trailing, 4)
                }

                ToolButton("chevron.left", "上一句歌词（←）", action: model.previousLyricLine)
                    .disabled(doc.lines.isEmpty || model.lyricIndex <= 0)
                ToolButton("chevron.right", "下一句歌词（→）", action: model.nextLyricLine)
                    .disabled(doc.lines.isEmpty || model.lyricIndex >= doc.lines.count - 1)

                Hairline(vertical: true).frame(height: 22)

                if doc.hasTimestamps && doc.syncWithTimestamps {
                    Text("LRC 同步")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Studio.blue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Studio.blue.opacity(0.14), in: Capsule())
                        .studioTooltip("当前按 QQ 音乐 LRC 时间戳随播放头同步")
                } else {
                    HStack(spacing: 4) {
                        Text(String(format: "基准 %.1fs", doc.secondsPerLine))
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(Studio.secondary)
                            .frame(minWidth: 58, alignment: .trailing)
                        Stepper("", value: Binding(
                            get: { doc.secondsPerLine },
                            set: { newVal in
                                model.updateLyrics { $0.secondsPerLine = min(15.0, max(1.0, newVal)) }
                            }
                        ), in: 1.0...15.0, step: 0.5)
                        .disabled(!model.canEdit)
                        .labelsHidden()
                        .controlSize(.small)
                    }
                    .studioTooltip("标准 10 字句的基准时长，系统会按每句实际字数自动增减滚词速度")
                }

                Button {
                    model.updateLyrics { $0.autoScrollEnabled.toggle() }
                } label: {
                    Text(doc.autoScrollEnabled ? "自动滚" : "手动翻")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                }
                .buttonStyle(StudioButtonStyle(accent: doc.autoScrollEnabled ? .primary : nil, ink: Studio.secondary))
                .disabled(!model.canEdit)
                .studioTooltip(doc.autoScrollEnabled ? "播放/录音时自动滚词（点击切为纯手动翻页）" : "纯手动模式：用 ← / → 翻页（点击开启自动滚词）")

                Button {
                    model.editLyrics()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "text.badge.plus")
                            .font(.system(size: 13, weight: .medium))
                        Text("编辑 / 导入")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                }
                .buttonStyle(StudioButtonStyle())
                .studioTooltip("输入歌词、粘贴或导入 QQ 音乐 .lrc 歌词文件")
                .disabled(!model.canEdit)

                ToolButton("xmark", "隐藏歌词提词器") {
                    model.toggleLyricsVisibility()
                }.disabled(!model.canEdit)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Studio.mist.opacity(0.42))
    }
}

/// Renders the active lyric line cleanly when it fits, and automatically step-scrolls
/// right every ~5 characters during playback when a long line overflows the viewport.
private struct ScrollingCurrentLyric: View {
    let text: String
    let isPlaceholder: Bool
    let lineIndex: Int
    let isPlaying: Bool
    let estimatedLineDuration: Double

    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @ViewState private var containerWidth: CGFloat = 0
    @ViewState private var textWidth: CGFloat = 0
    @ViewState private var stepIndex: Int = 0

    private var overflow: CGFloat { max(0, textWidth - containerWidth) }

    private struct ScrollID: Equatable {
        let line: Int
        let text: String
        let duration: Double
        let active: Bool
        let overflowing: Bool
    }

    var body: some View {
        let label = Text(text).font(.system(size: 18, weight: .bold)).lineLimit(1)
        // Let a normal, truncatable label participate in centering. The full
        // width text in its overlay can never push the controls out of view.
        label.hidden()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
            .overlay(alignment: .leading) {
                label
                    .foregroundStyle(isPlaceholder ? Studio.secondary : Studio.ink)
                    .fixedSize(horizontal: true, vertical: false)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                    .offset(x: -min(overflow, CGFloat(stepIndex * 5) * textWidth / CGFloat(max(1, text.count))))
            }
            .clipped()
            .task(id: ScrollID(line: lineIndex, text: text, duration: estimatedLineDuration,
                               active: isPlaying, overflowing: overflow > 4)) {
                stepIndex = 0
                guard isPlaying, !isPlaceholder, overflow > 4 else { return }
                let count = max(1, text.count)
                let interval = max(0.1, estimatedLineDuration * 5 / Double(count))
                while CGFloat(stepIndex * 5) * textWidth / CGFloat(count) < overflow {
                    do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                    withAnimation(reducedMotion ? nil : .easeInOut(duration: min(interval * 0.7, 0.35))) { stepIndex += 1 }
                }
            }
    }
}

struct LyricsEditorSheet: View {
    let model: WorkspaceViewModel
    @Bindable var draft: LyricsDraft
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let hasTS = draft.preview?.lines.first?.timestampSec != nil
        let lineCount = draft.preview?.lines.count ?? 0
        return VStack(alignment: .leading, spacing: 18) {
            // Header row: clear left-aligned title + restrained secondary actions
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("歌词提词器")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Studio.ink)
                    Text("每行一句纯文本，或导入 QQ 音乐 .lrc 时间戳歌词")
                        .font(.system(size: 13))
                        .foregroundStyle(Studio.secondary)
                }
                Spacer()
                Button {
                    model.importLyricsFile()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 13.5, weight: .medium))
                        Text("导入 LRC / TXT")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Studio.ink.opacity(0.08), in: Capsule(style: .continuous))
                }
                .buttonStyle(StudioButtonStyle())

                Button {
                    draft.paste(NSPasteboard.general.string(forType: .string))
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 13.5, weight: .medium))
                        Text("剪贴板粘贴")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Studio.ink.opacity(0.08), in: Capsule(style: .continuous))
                }
                .buttonStyle(StudioButtonStyle())
            }

            // Spacious poetry-grade lyrics editor (no monospace, no ugly scrollbar gutter)
            ZStack(alignment: .topLeading) {
                if draft.text.isEmpty {
                    Text("在此粘贴或输入歌词，每行一句…\n支持标准 QQ 音乐 [00:12.34] 时间戳格式")
                        .font(.system(size: 15))
                        .lineSpacing(6)
                        .foregroundStyle(Studio.secondary.opacity(0.65))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $draft.text)
                    .font(.system(size: 15, weight: .regular))
                    .lineSpacing(6)
                    .foregroundStyle(Studio.ink)
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.never)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, minHeight: 256, maxHeight: .infinity)
            .background(
                Studio.ink.opacity(colorScheme == .dark ? 0.065 : 0.04),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Studio.edge, lineWidth: 1)
            )

            // Status strip
            HStack(spacing: 12) {
                Text("已识别 \(lineCount) 行")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Studio.ink)
                Text(hasTS ? "含 QQ 音乐 LRC 时间戳" : "按字数智能估速模式")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(hasTS ? Studio.blue : Studio.secondary)
                if let importHint = draft.hint {
                    Text("· \(importHint)")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Studio.secondary)
                }
                Spacer()
                if !draft.text.isEmpty {
                    Button {
                        draft.text = ""
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "trash")
                                .font(.system(size: 12, weight: .medium))
                            Text("清空")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .foregroundStyle(Studio.recordSignal)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                    }
                    .buttonStyle(StudioButtonStyle(ink: Studio.recordSignal))
                }
            }

            Hairline()

            // Timing controls (smooth continuous sliders, no tick marks)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("按字数估算基准语速")
                            .font(.system(size: 14, weight: .medium))
                        Text("设定标准 10 字句的停留时长，长短句自动按字数伸缩")
                            .font(.system(size: 12))
                            .foregroundStyle(Studio.secondary)
                    }
                    Spacer()
                    Slider(value: $draft.secondsPerLine, in: 1.0...15.0)
                        .frame(width: 170)
                    Text(String(format: "%.1f 秒", draft.secondsPerLine))
                        .font(.system(size: 13.5, weight: .semibold))
                        .monospacedDigit()
                        .frame(width: 54, alignment: .trailing)
                }

                if hasTS {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("按 LRC 时间戳随播放头同步")
                                .font(.system(size: 14, weight: .medium))
                            Text("关闭后可切回按字数估速自动滚词")
                                .font(.system(size: 12))
                                .foregroundStyle(Studio.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: $draft.syncWithTimestamps)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(Studio.selectedSegment)
                    }
                    if draft.syncWithTimestamps {
                        HStack(spacing: 14) {
                            Text("歌词时间偏移微调")
                                .font(.system(size: 14, weight: .medium))
                            Spacer()
                            Slider(value: $draft.timeOffsetSec, in: -10.0...10.0)
                                .frame(width: 170)
                            Text(String(format: "%+.1f 秒", draft.timeOffsetSec))
                                .font(.system(size: 13.5, weight: .semibold))
                                .monospacedDigit()
                                .frame(width: 58, alignment: .trailing)
                        }
                    }
                }
            }

            Hairline()

            // Footer: subtle hint + single primary CTA
            HStack(spacing: 12) {
                Text("随时按键盘 ← / → 方向键手动翻页歌词")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Studio.secondary)
                Spacer()
                Button {
                    model.lyricsEditor = nil
                } label: {
                    Text("取消")
                        .font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 18)
                        .frame(height: 36)
                        .background(Studio.ink.opacity(0.08), in: Capsule(style: .continuous))
                }
                .buttonStyle(StudioButtonStyle())
                .keyboardShortcut(.cancelAction)

                Button {
                    model.applyDraft(draft)
                } label: {
                    Text("应用歌词")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 22)
                        .frame(height: 36)
                }
                .buttonStyle(StudioButtonStyle(accent: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(draft.preview == nil)
            }
        }
        .padding(28)
        .frame(width: 680, height: 580)
        .background {
            LinearGradient(
                colors: colorScheme == .dark
                    ? [Color(red: 0.085, green: 0.112, blue: 0.165), Color(red: 0.065, green: 0.088, blue: 0.132)]
                    : [Color(red: 0.99, green: 0.995, blue: 1.0), Color(red: 0.955, green: 0.965, blue: 0.982)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .font(Studio.body)
        .foregroundStyle(Studio.ink)
        .tint(Studio.blue)
        .disabled(draft.loading || model.panels.isPresenting)
        .task(id: draft.text) { await draft.updatePreview() }
    }
}
