import SwiftUI
import VocalDeskCore

struct TimelineCanvasView: View {
    let model: WorkspaceViewModel
    @Environment(\.displayScale) private var scale
    @ViewState private var scroll = ScrollPosition(point: .zero)
    @ViewState private var origin = CGPoint.zero
    @ViewState private var drag: TimelineEdit?
    @ViewState private var preview: Preview?
    @ViewState private var resumePlayback: Bool?
    @ViewState private var dropTarget = false
    @ViewState private var showAddTrack = false
    @GestureState private var dragging = false
    @ViewState private var minimumDuration = 120.0

    private struct Preview {
        let clip: Clip
        let destination: UUID
    }

    private var time: TimeScale { TimeScale(pointsPerSecond: model.pixelsPerSecond, offset: origin.x) }
    private var painter: TimelinePainter {
        TimelinePainter(time: time, grid: BeatGrid(model.project), pixel: 1 / scale)
    }
    private var displayed: Project {
        var project = model.project
        if let drag, let preview { drag.apply(preview.clip, to: preview.destination, in: &project) }
        return project
    }

    var body: some View {
        GeometryReader { proxy in
            let size = CGSize(width: max(1, proxy.size.width - Studio.headerWidth),
                              height: max(1, proxy.size.height - Studio.rulerHeight))
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    trackActions
                    headers(height: size.height)
                }
                .frame(width: Studio.headerWidth)
                .overlay(alignment: .trailing) { Hairline(vertical: true) }

                VStack(spacing: 0) {
                    ruler
                    timeline(size)
                }
                .overlay(alignment: .topLeading) {
                    TransportOverlay(model: model, time: time, size: size, top: origin.y, scroll: $scroll,
                                     minimumDuration: $minimumDuration)
                        .allowsHitTesting(false)
                }
                .frame(width: size.width).clipped()
            }
            .onChange(of: dragging) { _, active in
                model.timelineDragging = active
                if !active {
                    drag = nil
                    preview = nil
                    finishScrub()
                }
            }
            .onDisappear { model.timelineDragging = false }
            .onChange(of: model.zoom) { old, _ in
                let cursor = Double(model.playhead) / Project.renderSampleRate
                let oldX = cursor * pow(2, old) - origin.x
                let anchor = (0...size.width).contains(oldX) ? oldX : size.width / 2
                let seconds = (origin.x + anchor) / pow(2, old)
                scroll.scrollTo(x: max(0, seconds * model.pixelsPerSecond - anchor))
            }
            .onChange(of: model.project.tracks.count) { before, after in
                if after > before { scroll.scrollTo(y: max(0, CGFloat(after) * Studio.rowHeight - size.height)) }
            }
        }
    }

    private var trackActions: some View {
        HStack(spacing: 12) {
            Button {
                StudioTooltipController.shared.dismiss()
                showAddTrack.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus").font(.system(size: 14, weight: .semibold))
                    Text("添加轨道").font(.system(size: 13.5, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Studio.secondary)
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
            }
            .buttonStyle(StudioButtonStyle())
            .popover(isPresented: $showAddTrack, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("新建轨道")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Studio.secondary)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 4)
                    StudioMenuOptionRow(symbol: "music.note", title: "添加伴奏轨", subtitle: "放置音乐伴奏或内录片段") {
                        showAddTrack = false
                        model.addTrack(.backing)
                    }
                    StudioMenuOptionRow(symbol: "mic.fill", title: "添加人声轨", subtitle: "录唱主唱、和声或分句补录") {
                        showAddTrack = false
                        model.addTrack(.vocal)
                    }
                }
                .padding(14)
                .frame(width: 248)
            }
            Spacer(minLength: 0)
            Button { model.chooseAudio() } label: {
                HStack(spacing: 1) {
                    Image(systemName: "square.and.arrow.down").padding(5)
                    Text("导入音频").padding(.trailing, 5)
                }
            }
            .buttonStyle(StudioButtonStyle())
        }
        .fontWeight(.medium).disabled(!model.canEdit)
        .padding(.horizontal, 14).frame(height: Studio.rulerHeight)
        .background(Studio.mist.opacity(0.28)).overlay(alignment: .bottom) { Hairline() }
    }

    private func headers(height: CGFloat) -> some View {
        Color.clear.frame(width: Studio.headerWidth, height: height)
            .overlay(alignment: .topLeading) {
                VStack(spacing: 0) {
                    ForEach(model.project.tracks) { track in
                        TrackHeaderView(model: model, track: track)
                            .dropDestination(for: URL.self) { urls, _ in
                                model.importAudio(urls, to: track.id, at: model.playhead)
                            }
                    }
                }
                .fixedSize().offset(y: -origin.y)
            }
            .clipped()
    }

    private var ruler: some View {
        let painter = painter
        return Canvas { context, size in painter.ruler(&context, size: size) }
            .frame(height: Studio.rulerHeight)
            .background(Studio.mist.opacity(0.28))
            .overlay(alignment: .bottom) { Hairline() }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { event in scrub(to: time.frame(event.location.x)) }
                .onEnded { _ in finishScrub() })
            .help("上方是时间，下方是小节与拍。点按或拖动定位。")
    }

    private func timeline(_ size: CGSize) -> some View {
        let project = displayed
        let end = project.tracks.map { track in
            (track.clips.map(\.endFrame).max() ?? 0) + track.latencyOffsetFrames
        }.max() ?? 0
        let seconds = max(minimumDuration, Double(end) / Project.renderSampleRate + 30)
        let width = max(size.width, seconds * model.pixelsPerSecond)
        let height = max(size.height, CGFloat(project.tracks.count) * Studio.rowHeight)
        return ScrollView([.horizontal, .vertical]) {
            Color.clear
                .frame(width: width, height: height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, active, _ in active = true }
                    .onChanged(updateDrag)
                    .onEnded { _ in finishDrag() })
                .modifier(TimelineMenu(hitTest: hitTest, menu: timelineContextMenu))
                .dropDestination(for: URL.self, action: { urls, point in
                    let target = track(at: point.y)?.id ?? model.selectedTrackID
                    return model.importAudio(urls, to: target, at: TimeScale(pointsPerSecond: model.pixelsPerSecond).frame(point.x))
                }, isTargeted: { dropTarget = $0 })
        }
        .scrollPosition($scroll)
        .onScrollGeometryChange(for: CGPoint.self, of: { $0.contentOffset }) { _, point in origin = point }
        .frame(width: size.width, height: size.height)
        .background { lanes(project).allowsHitTesting(false) }
        .overlay {
            if dropTarget { Rectangle().strokeBorder(Studio.blue, lineWidth: 2).allowsHitTesting(false) }
        }
        .clipped()
    }

    private func lanes(_ project: Project) -> some View {
        let painter = painter
        let waves = model.waveforms
        let focus = preview?.destination ?? model.selectedTrackID
        let selection = model.selectedClipID
        let top = origin.y
        let idle = model.take == nil
        return Canvas { context, size in
            painter.ticks(&context, size: size, ruler: false)
            for (i, track) in project.tracks.enumerated() {
                let y = CGFloat(i) * Studio.rowHeight - top
                guard y < size.height, y + Studio.rowHeight > 0 else { continue }
                painter.lane(track, y: y, width: size.width, waves: waves, selected: selection,
                             focused: track.id == focus, in: &context)
                if idle && track.clips.isEmpty && i < 2 && project.assets.isEmpty {
                    let hint = track.role == .backing ? "将伴奏文件拖到这里" : "点按录制，开始录人声"
                    painter.text(hint, x: 26, y: y + Studio.rowHeight / 2, color: Studio.secondary, in: &context)
                }
            }
        }
        .background(Studio.canvas.opacity(0.18))
    }

    private func track(at y: CGFloat) -> Track? {
        let index = Int(floor(y / Studio.rowHeight))
        return model.project.tracks.indices.contains(index) ? model.project.tracks[index] : nil
    }

    @ViewBuilder
    private func timelineContextMenu(at point: CGPoint) -> some View {
        let scale = TimeScale(pointsPerSecond: model.pixelsPerSecond)
        let clickFrame = scale.frame(point.x)
        if !model.canEdit {
            Text("当前无法编辑时间线")
        } else if let hit = hitTest(point), let hitTrack = model.track(hit.trackID) {
            let localPlayhead = model.playhead - hitTrack.latencyOffsetFrames
            let canSplitAtPlayhead = localPlayhead > hit.clip.timelineStartFrame && localPlayhead < hit.clip.endFrame

            Button("切断（⌘B）") {
                model.splitClip(trackID: hit.trackID, clipID: hit.clip.id, atAudibleFrame: model.playhead)
            }
            .disabled(!canSplitAtPlayhead)

            Button("复制片段") {
                model.duplicateClip(trackID: hit.trackID, clipID: hit.clip.id)
            }

            Button("对齐到 0:00 起点") {
                model.alignClipToZero(trackID: hit.trackID, clipID: hit.clip.id)
            }

            if hitTrack.clips.count > 1 {
                Button("合并该轨道全部片段（⌘J）") {
                    model.select(hit.trackID, clip: hit.clip.id)
                    model.mergeClips()
                }
            }

            Divider()

            Button("删除片段", role: .destructive) {
                model.deleteClip(trackID: hit.trackID, clipID: hit.clip.id)
            }
        } else {
            let targetTrack = track(at: point.y) ?? model.selectedTrack
            Button("移动播放头到此处") {
                model.seek(to: clickFrame)
            }
            if let targetTrack {
                Button("导入音频到「\(targetTrack.name)」…") {
                    model.select(targetTrack.id)
                    model.chooseAudio(for: targetTrack.id)
                }
                if targetTrack.clips.count > 1 {
                    Button("合并「\(targetTrack.name)」全部片段（⌘J）") {
                        model.select(targetTrack.id)
                        model.mergeClips()
                    }
                }
            }
        }
    }

    private func hitTest(_ point: CGPoint) -> TimelineEdit? {
        guard let track = track(at: point.y), model.canEdit else { return nil }
        let y = point.y.truncatingRemainder(dividingBy: Studio.rowHeight)
        guard (10...Studio.rowHeight - 10).contains(y) else { return nil }
        let coordinates = TimeScale(pointsPerSecond: model.pixelsPerSecond)
        var hit: TimelineEdit?
        for clip in track.clips {
            let x = coordinates.x(clip.timelineStartFrame + track.latencyOffsetFrames)
            let end = coordinates.x(clip.endFrame + track.latencyOffsetFrames)
            guard point.x >= x, point.x <= max(x + 1, end) else { continue }
            let handle = min(8, (end - x) / 4)
            let kind: TimelineEdit.Kind = point.x - x < handle ? .trimLeft :
                (end - point.x < handle ? .trimRight : .move)
            let length = model.sources[clip.sourceID].map { Int64($0.frameCount) } ?? (clip.srcStartFrame + clip.lengthFrames)
            let candidate = TimelineEdit(clip: clip, trackID: track.id, kind: kind, sourceFrames: length)
            // The selected edge remains grabbable under an overlapping take.
            if clip.id == model.selectedClipID && kind != .move { return candidate }
            if clip.timelineStartFrame >= (hit?.clip.timelineStartFrame ?? .min) { hit = candidate }
        }
        return hit
    }

    private func updateDrag(_ event: DragGesture.Value) {
        guard model.canEdit else { return }
        let coordinates = TimeScale(pointsPerSecond: model.pixelsPerSecond)
        if drag == nil && resumePlayback == nil {
            NSApp.keyWindow?.makeFirstResponder(nil)
            drag = hitTest(event.startLocation)
            if let drag { model.select(drag.trackID, clip: drag.clip.id) }
            else if let track = track(at: event.startLocation.y) { model.select(track.id) }
        }
        guard let drag else { scrub(to: coordinates.frame(event.location.x)); return }
        let delta = event.translation
        guard abs(delta.width) >= 2 || abs(delta.height) >= 2 else { preview = nil; return }
        let target = drag.kind == .move ? track(at: event.location.y) : nil
        guard let source = model.track(drag.trackID) else { return }
        let destination = target ?? source
        let shift = source.latencyOffsetFrames - destination.latencyOffsetFrames
        let result = drag.preview(delta: coordinates.frame(delta.width) + shift, destination: destination) { frame in
            guard model.snapEnabled, !NSEvent.modifierFlags.contains(.option) else { return frame }
            return BeatGrid(model.project).snapped(frame, playhead: model.playhead,
                                                   tolerance: 7 * coordinates.framesPerPoint)
        }
        preview = Preview(clip: result, destination: destination.id)
    }

    private func finishDrag() {
        if let drag, let preview { model.commit(drag, result: preview.clip, destination: preview.destination) }
        drag = nil
        preview = nil
        finishScrub()
    }

    private func scrub(to frame: Int64) {
        guard model.canEdit else { return }
        if resumePlayback == nil {
            resumePlayback = model.playing
            if model.playing { model.togglePlayback() }
        }
        model.seek(to: frame)
    }

    private func finishScrub() {
        if resumePlayback == true && !model.playing { model.togglePlayback() }
        resumePlayback = nil
    }
}

/// Keep high-frequency playhead updates separate from waveform rendering.
private struct TransportOverlay: View {
    let model: WorkspaceViewModel
    let time: TimeScale
    let size: CGSize
    let top: CGFloat
    @Binding var scroll: ScrollPosition
    @Binding var minimumDuration: Double

    var body: some View {
        let x = time.x(model.playhead)
        let color = model.take == nil ? Studio.blue : Studio.record
        let take = model.take
        let lane = model.project.tracks.firstIndex { $0.id == take?.trackID }
        Canvas { context, bounds in
            if let take, let lane, x > time.x(take.start) {
                let start = max(0, time.x(take.start))
                let y = Studio.rulerHeight + CGFloat(lane) * Studio.rowHeight - top + 10
                let region = CGRect(x: start, y: y, width: max(0, x - start), height: Studio.rowHeight - 20)
                let body = CGRect(x: 0, y: Studio.rulerHeight, width: size.width, height: size.height)
                if region.intersects(body) {
                    context.fill(Path(region.intersection(body)), with: .color(Studio.record.opacity(0.15)))
                }
            }
            context.fill(Path(CGRect(x: x - 0.75, y: 0, width: 1.5, height: bounds.height)), with: .color(color))
            var head = Path()
            head.move(to: CGPoint(x: x - 6, y: 0))
            head.addLine(to: CGPoint(x: x + 6, y: 0))
            head.addLine(to: CGPoint(x: x, y: 9))
            head.closeSubpath()
            context.fill(head, with: .color(color))
        }
        .onChange(of: model.playhead) { _, frame in
            let seconds = Double(frame) / Project.renderSampleRate
            if seconds > minimumDuration - 15 { minimumDuration = seconds + 60 }
            if model.playing && (x >= size.width - 12 || x < 0) {
                scroll.scrollTo(x: max(0, seconds * time.pointsPerSecond - size.width * 0.2))
            } else if !model.playing && frame == 0 { scroll.scrollTo(x: 0) }
        }
    }
}

/// Pointer motion must not invalidate the waveform canvas or every track header.
private struct TimelineMenu<MenuContent: View>: ViewModifier {
    let hitTest: (CGPoint) -> TimelineEdit?
    let menu: (CGPoint) -> MenuContent
    @ViewState private var point: CGPoint?

    func body(content: Content) -> some View {
        content
            .onContinuousHover { phase in
                if case .active(let position) = phase {
                    point = position
                    if let hit = hitTest(position) {
                        (hit.kind == .move ? NSCursor.openHand : NSCursor.resizeLeftRight).set()
                    } else { NSCursor.arrow.set() }
                } else {
                    NSCursor.arrow.set()
                }
            }
            .contextMenu { if let point { menu(point) } }
    }
}
