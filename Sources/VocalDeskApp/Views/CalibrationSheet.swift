import SwiftUI
import VocalDeskCore

struct CalibrationSheet: View {
    let model: WorkspaceViewModel
    @ViewState private var running = false
    @ViewState private var result: CalibrationProfile?
    @ViewState private var error: String?
    @ViewState private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("回环校准").font(.system(size: 20, weight: .semibold))
            Text("请将音频接口的输出接回输入，关闭直接监听并调低音量。开始后会播放两次短音，录音只用于测量延迟。")
                .fixedSize(horizontal: false, vertical: true)
            Hairline()
            row("输出", model.devices?.output?.name ?? "未连接")
            row("输入", model.devices?.input?.name ?? "未连接")
            if let id = model.calibrationID, let track = model.track(id) {
                row("应用到", track.name)
            }
            Hairline()
            if let result {
                let ms = Double(result.roundTripLatencyFrames) * 1000 / Project.renderSampleRate
                row("延迟微调", String(format: "−%.2f ms", ms))
                Text("应用后将记住这组设备的延迟，供新录音使用。").foregroundStyle(Studio.secondary)
            } else if running {
                HStack { ProgressView().controlSize(.small); Text("正在测量往返延迟") }
            } else if let error {
                Text(error).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                action("取消") {
                    task?.cancel()
                    model.calibrationID = nil
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                action(result == nil ? "开始测量" : "重新测量", primary: result == nil, perform: measure)
                    .disabled(running || model.devices?.input == nil || model.devices?.output == nil)
                if let result {
                    action("应用", primary: true) { model.applyCalibration(result) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .font(Studio.body).foregroundStyle(Studio.ink).tint(Studio.blue)
        .padding(28).frame(width: 454)
        .studioCard()
        .presentationBackground(.clear)
        .interactiveDismissDisabled(running)
        .onDisappear { task?.cancel() }
    }

    private func action(_ title: String, primary: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).fontWeight(primary ? .semibold : .medium)
                .padding(.horizontal, 16).frame(height: 32)
        }
        .buttonStyle(StudioButtonStyle(accent: primary ? .primary : nil))
        .background(Studio.elevated).clipShape(Capsule())
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(Studio.secondary)
            Spacer()
            Text(value).monospacedDigit().lineLimit(1)
        }
    }

    private func measure() {
        running = true
        error = nil
        result = nil
        task = Task {
            defer { running = false }
            do {
                result = try await LoopbackTest.run()
                if result == nil { error = "未测到稳定回声。请检查接线和音量，确认延迟在 200 ms 内。" }
            } catch AudioError.microphonePermissionRequired {
                error = "请在系统设置中允许麦克风访问。"
            } catch let failure as CocoaError where failure.code == .executableNotLoadable {
                error = failure.localizedDescription
            } catch {
                self.error = "测量中断，请检查输入和输出设备。"
            }
        }
    }
}
