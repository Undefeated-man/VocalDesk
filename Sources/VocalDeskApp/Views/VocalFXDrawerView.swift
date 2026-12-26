import SwiftUI
import VocalDeskCore

struct VocalFXDrawerView: View {
    let model: WorkspaceViewModel
    let track: Track

    private var fx: VocalFXState { track.fxState }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("轨道效果").font(Studio.title)
                Text(track.name).foregroundStyle(Studio.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                ToolButton("xmark", "收起效果面板") { model.inspectorID = nil }
            }
            .padding(.horizontal, 18).frame(height: 56)
            Hairline()
            ScrollView {
                VStack(alignment: .leading, spacing: Studio.gap) {
                    presets
                    Hairline()
                    space
                    Hairline()
                    EQEditor(bands: binding(\.eqBands), adjusting: model.setAdjusting)
                    Hairline()
                    compression
                    Hairline()
                    noiseGate
                }
                .padding(18)
                .disabled(!model.canEdit)
            }
        }
        .monospacedDigit()
    }

    // Resolve against the latest project, including edits made between SwiftUI redraws.
    private func binding<Value>(_ path: WritableKeyPath<VocalFXState, Value>) -> Binding<Value> {
        Binding(get: { (model.track(track.id)?.fxState ?? fx)[keyPath: path] },
                set: { newValue in model.updateFX(on: track.id) { $0[keyPath: path] = newValue } })
    }

    private var presets: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("一键模式预设").font(Studio.title)
                if fx.presetID == .custom {
                    Text("已修改").foregroundStyle(Studio.secondary)
                }
                Spacer()
                Button("还原") { model.restorePreset(on: track.id) }
                    .buttonStyle(StudioButtonStyle(ink: Studio.blue))
                    .disabled(fx.presetID != .custom)
                    .help("还原到修改前的预设")
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(VocalFXPreset.builtIns) { preset in
                    let active = fx.presetID == preset.id
                    let modified = fx.modifiedFrom == preset.id
                    Button {
                        model.applyPreset(preset, on: track.id)
                    } label: {
                        Text(preset.name)
                            .fontWeight(active ? .semibold : .medium)
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(StudioButtonStyle(accent: active ? .primary : nil))
                    .background(Studio.elevated).clipShape(Capsule())
                    .overlay { if modified { Capsule().strokeBorder(Studio.blue, lineWidth: 1).allowsHitTesting(false) } }
                    .accessibilityValue(active ? "已选中" : modified ? "已修改" : "")
                }
            }
        }
    }

    private var space: some View {
        VStack(spacing: 7) {
            FXSwitch("混响与空间感", isOn: binding(\.reverb.isEnabled))
            Group {
                slider("干湿比", \.reverb.wetDryMix, 0...100, "%.0f%%")
                slider("空间感", \.reverb.spaceSize, 0...100, "%.0f%%")
                slider("预延迟", \.reverb.preDelayMs, 0...80, "%.0f ms")
                slider("明亮度", \.reverb.brightness, 0...100, "%.0f%%")
            }
            .disabled(!fx.reverb.isEnabled)
        }
    }

    private var compression: some View {
        VStack(spacing: 7) {
            FXSwitch("压缩器", isOn: binding(\.compressor.isEnabled))
            Group {
                slider("压缩阈值", \.compressor.thresholdDb, -40...0, "%.1f dB")
                slider("压缩比（余量）", \.compressor.headRoomDb, 0.1...40, "%.1f dB")
                    .help("余量越小，压缩越强。压缩比随输入电平变化。")
                slider("增益补偿", \.compressor.makeupGainDb, -6...18, "%+.1f dB")
                DisclosureGroup("启动与释放") {
                    slider("启动", \.compressor.attackSec, 0.0001...0.2, "%.1f ms", scale: 1_000)
                    slider("释放", \.compressor.releaseSec, 0.01...3, "%.0f ms", scale: 1_000)
                }
            }
            .disabled(!fx.compressor.isEnabled)
        }
    }

    private var noiseGate: some View {
        VStack(spacing: 7) {
            FXSwitch("噪声门", isOn: binding(\.gate.isEnabled))
            Group {
                slider("噪声门阈值", \.gate.thresholdDb, -70...0, "%.1f dB")
                DisclosureGroup("启动、释放与衰减") {
                    slider("启动", \.gate.attackMs, 0.1...100, "%.1f ms")
                    slider("释放", \.gate.releaseMs, 5...2_000, "%.0f ms")
                    slider("衰减", \.gate.reductionDb, 0...90, "%.1f dB")
                }
            }
            .disabled(!fx.gate.isEnabled)
        }
    }

    private func slider(_ title: String, _ key: WritableKeyPath<VocalFXState, Float>,
                        _ range: ClosedRange<Float>, _ format: String, scale: Float = 1) -> some View {
        FXSlider(title: title, value: binding(key), range: range,
                 readout: String(format: format, fx[keyPath: key] * scale), adjusting: model.setAdjusting)
    }
}

private struct FXSwitch: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        HStack {
            Text(title).font(Studio.title)
            Spacer()
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
                .tint(Studio.Accent.primary.fill)
        }
    }
}

private struct FXSlider: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    let readout: String
    let adjusting: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(Studio.secondary).frame(minWidth: 52, alignment: .leading)
            Slider(value: $value, in: range, onEditingChanged: adjusting)
                .accessibilityLabel(title).accessibilityValue(readout)
            Text(readout).frame(width: 73, alignment: .trailing)
        }
        .lineLimit(1).frame(minHeight: 23)
    }
}

private extension EQFilterType {
    var title: String {
        switch self {
        case .highPass: "高通"
        case .lowShelf: "低频搁架"
        case .parametric: "峰值"
        case .highShelf: "高频搁架"
        }
    }
}

private struct EQEditor: View {
    @Binding var bands: [EQBandSettings]
    let adjusting: (Bool) -> Void
    @ViewState private var selected = 2
    static let names = ["低频", "中低频", "临场感", "空气感"]

    var body: some View {
        let band = bands[selected]
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("可视化参数 EQ").font(Studio.title)
                Spacer()
                Text(String(format: "%.0f Hz · %+.1f dB", band.frequency, band.controlGainDb))
                    .foregroundStyle(Studio.secondary)
            }
            EQPlot(bands: $bands, selected: $selected, adjusting: adjusting)
                .frame(height: 172)
                .help("拖动控制点调整频率和增益。高通的纵向位置控制截止频率处的增益。")
            Picker("频段", selection: $selected) {
                ForEach(Self.names.indices, id: \.self) { index in
                    Text(Self.names[index]).tag(index)
                }
            }
            .labelsHidden().pickerStyle(.segmented).tint(Studio.selectedSegment)
            HStack {
                Picker("滤波类型", selection: $bands[selected].filterType) {
                    ForEach(EQFilterType.allCases, id: \.self) { type in Text(type.title).tag(type) }
                }
                .labelsHidden().frame(width: 106)
                Spacer()
                Toggle("启用本段", isOn: $bands[selected].isEnabled)
                    .toggleStyle(.switch).controlSize(.small).tint(Studio.Accent.primary.fill)
                    .accessibilityLabel("启用\(Self.names[selected])频段")
            }
            FXSlider(title: "频率", value: logFrequency, range: 0...1,
                     readout: String(format: "%.0f Hz", band.frequency), adjusting: adjusting)
            if band.filterType != .highPass {
                FXSlider(title: "增益", value: $bands[selected].gainDb, range: -12...12,
                         readout: String(format: "%+.1f dB", band.gainDb), adjusting: adjusting)
            }
            FXSlider(title: "Q 值", value: $bands[selected].q, range: 0.3...8,
                     readout: String(format: "%.2f", band.q), adjusting: adjusting)
        }
    }

    private var logFrequency: Binding<Float> {
        Binding(get: { Float(EQPlot.position(bands[selected].frequency)) },
                set: { bands[selected].frequency = EQPlot.frequency(CGFloat($0)) })
    }
}

private extension EQBandSettings {
    // At its corner a high-pass has magnitude Q. Other handles represent the gain parameter.
    var controlGainDb: Float { filterType == .highPass ? 20 * log10(q) : gainDb }
}

private struct EQPlot: View {
    @Binding var bands: [EQBandSettings]
    @Binding var selected: Int
    let adjusting: (Bool) -> Void
    @ViewState private var drag: (index: Int, center: CGPoint)?

    static func position(_ frequency: Float) -> CGFloat {
        log10(Double(frequency) / 20) / 3
    }

    static func frequency(_ fraction: CGFloat) -> Float {
        Float(20 * pow(1_000, min(1, max(0, Double(fraction)))))
    }

    private func point(_ band: EQBandSettings, in plot: CGRect) -> CGPoint {
        let gain = band.controlGainDb
        return CGPoint(x: plot.minX + Self.position(band.frequency) * plot.width,
                       y: plot.midY - CGFloat(min(12, max(-12, gain))) * plot.height / 24)
    }

    var body: some View {
        GeometryReader { proxy in
            let plot = CGRect(x: 34, y: 12, width: max(1, proxy.size.width - 52),
                              height: max(1, proxy.size.height - 44))
            let settings = bands
            let current = selected
            Canvas { context, _ in
                drawGrid(in: plot, context: &context)
                drawCurve(BiquadFrequencyResponse(bands: settings), in: plot, context: &context)
                for i in settings.indices where i != current {
                    drawPoint(settings[i], selected: false, in: plot, context: &context)
                }
                drawPoint(settings[current], selected: true, in: plot, context: &context)
            }
            .accessibilityHidden(true)
            // A Canvas does not expose individual hit targets to AppKit or VoiceOver.
            // The buttons use the same plot coordinates as the drawn points.
            .overlay {
                ZStack(alignment: .topLeading) {
                    ForEach(settings.indices, id: \.self) { index in
                        let band = settings[index]
                        Button { selected = index } label: {
                            Color.clear.frame(width: 32, height: 32).contentShape(Circle())
                        }
                        .buttonStyle(StudioButtonStyle()).clipShape(Circle())
                        .accessibilityLabel("选择\(EQEditor.names[index])频段")
                        .accessibilityValue(String(format: "%.0f Hz · %+.1f dB", band.frequency, band.controlGainDb))
                        .simultaneousGesture(gesture(index: index, in: plot))
                        .position(point(band, in: plot))
                        .zIndex(index == current ? 1 : 0)
                    }
                }
            }
            .onDisappear { endDrag() }
        }
    }

    private func drawGrid(in plot: CGRect, context: inout GraphicsContext) {
        for db in stride(from: -12, through: 12, by: 6) {
            let y = plot.midY - CGFloat(db) * plot.height / 24
            var line = Path()
            line.move(to: CGPoint(x: plot.minX, y: y))
            line.addLine(to: CGPoint(x: plot.maxX, y: y))
            context.stroke(line, with: .color(db == 0 ? Studio.secondary : Studio.edge), lineWidth: 0.7)
            if db.isMultiple(of: 12) {
                let label = Text(db == 0 ? "0" : String(format: "%+d", db))
                    .font(Studio.body).monospacedDigit().foregroundColor(Studio.secondary)
                context.draw(label, at: CGPoint(x: plot.minX - 10, y: y), anchor: .trailing)
            }
        }
        for f: Float in [20, 100, 1_000, 5_000, 20_000] {
            let x = plot.minX + plot.width * Self.position(f)
            var line = Path()
            line.move(to: CGPoint(x: x, y: plot.minY))
            line.addLine(to: CGPoint(x: x, y: plot.maxY))
            context.stroke(line, with: .color(Studio.edge), lineWidth: 0.7)
            let label = Text(f >= 1_000 ? "\(Int(f / 1_000))k" : "\(Int(f))")
                .font(Studio.body).monospacedDigit().foregroundColor(Studio.secondary)
            context.draw(label, at: CGPoint(x: x, y: plot.maxY + 20))
        }
    }

    private func drawCurve(_ response: BiquadFrequencyResponse, in plot: CGRect, context: inout GraphicsContext) {
        var curve = Path()
        let steps = max(2, Int(plot.width * 2))
        for i in 0...steps {
            let fraction = CGFloat(i) / CGFloat(steps)
            let db = response.magnitudeDb(at: Double(Self.frequency(fraction)))
            let p = CGPoint(x: plot.minX + fraction * plot.width, y: plot.midY - CGFloat(db) * plot.height / 24)
            if i == 0 { curve.move(to: p) } else { curve.addLine(to: p) }
        }
        var fill = curve
        fill.addLine(to: CGPoint(x: plot.maxX, y: plot.midY))
        fill.addLine(to: CGPoint(x: plot.minX, y: plot.midY))
        fill.closeSubpath()
        var layer = context
        layer.clip(to: Path(plot))
        layer.fill(fill, with: .color(Studio.blue.opacity(0.1)))
        layer.stroke(curve, with: .color(Studio.blue), lineWidth: 2)
    }

    private func drawPoint(_ band: EQBandSettings, selected: Bool, in plot: CGRect,
                           context: inout GraphicsContext) {
        let center = point(band, in: plot)
        let radius: CGFloat = selected ? 7 : 5
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
        let color = band.isEnabled ? Studio.blue : Studio.secondary
        if selected {
            context.stroke(Path(ellipseIn: rect.insetBy(dx: -4, dy: -4)), with: .color(color), lineWidth: 1)
        }
        let dot = Path(ellipseIn: rect)
        context.fill(dot, with: .color(band.isEnabled ? color : Studio.surface))
        context.stroke(dot, with: .color(band.isEnabled ? Studio.surface : color), lineWidth: 2)
    }

    private func gesture(index: Int, in plot: CGRect) -> some Gesture {
        // The hit target follows the handle. Measure translation in a stationary space.
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { event in
                if drag == nil {
                    selected = index
                    drag = (index, point(bands[index], in: plot))
                    adjusting(true)
                }
                guard let drag, event.translation != .zero else { return }
                let x = drag.center.x + event.translation.width
                let y = drag.center.y + event.translation.height
                var band = bands[drag.index]
                band.frequency = Self.frequency((x - plot.minX) / plot.width)
                let db = Float(min(12, max(-12, (plot.midY - y) * 24 / plot.height)))
                if band.filterType == .highPass {
                    if event.translation.height != 0 { band.q = pow(10, db / 20) }
                } else {
                    band.gainDb = db
                }
                band.isEnabled = true
                bands[drag.index] = band
            }
            .onEnded { _ in endDrag() }
    }

    private func endDrag() {
        guard drag != nil else { return }
        drag = nil
        adjusting(false)
    }
}
