import SwiftUI

/// 手持/桌面弱声增强实时录音控制台（熄屏或切去微信回消息时录音不会中断）
struct VoiceMemoRecorderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var recorder: VoiceRecorderEngine
    @ObservedObject var store: VoiceMemoStore
    let onFinishedMemo: (UUID) -> Void

    @State private var confirmCancel = false
    @State private var bookmarkFlash = false

    private static let cobaltBlue = AppTheme.brand
    private static let mintGreen = AppTheme.success
    private static let amberOrange = AppTheme.warning
    private static let coralRed = AppTheme.danger

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    headerStatusCard
                    dualTrackMonitorCard
                    liveDraftCard
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
            }
            .background(AppTheme.pageBackground)
            .safeAreaInset(edge: .bottom) {
                bottomControlDock
            }
            .navigationTitle("语音拾音中")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("收起") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("放弃", role: .destructive) {
                        confirmCancel = true
                    }
                    .foregroundStyle(Self.coralRed)
                }
            }
            .interactiveDismissDisabled(recorder.isRecording)
            .confirmationDialog("确定放弃本次录音？", isPresented: $confirmCancel, titleVisibility: .visible) {
                Button("放弃并删除已录音频", role: .destructive) {
                    Task {
                        await recorder.cancelRecording()
                        dismiss()
                    }
                }
                Button("继续录音", role: .cancel) {}
            } message: {
                Text("已录制的 \(VoiceMemoRecord.formatClock(recorder.elapsedSeconds)) 音频将被直接删除。")
            }
        }
    }

    // MARK: - Cards

    private var headerStatusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 8) {
                    Circle()
                        .fill(recorder.isPaused ? Self.amberOrange : Self.coralRed)
                        .frame(width: 10, height: 10)
                    Text(recorder.isPaused ? "已暂停" : "正在录音")
                        .font(.subheadline.weight(.semibold))
                }
                Spacer()
                Text(VoiceMemoRecord.formatClock(recorder.elapsedSeconds))
                    .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(recorder.isPaused ? Color.secondary : Self.coralRed)
            }

            HStack(spacing: 8) {
                Label(recorder.activeInputName, systemImage: "mic.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text("熄屏 / 切微信不断录")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Self.mintGreen)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Self.mintGreen.opacity(0.14), in: Capsule())
            }

            if let notice = recorder.interruptionNotice {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Self.amberOrange)
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.primary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Self.amberOrange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }

            if let err = recorder.errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(Self.coralRed)
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private var dualTrackMonitorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("弱声增强实时监听")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if recorder.appliedBoostDB >= 3.0 {
                    Text(String(format: "正在提亮 +%.0f dB", recorder.appliedBoostDB))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Self.mintGreen)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Self.mintGreen.opacity(0.14), in: Capsule())
                } else {
                    Text("Measurement 无门限")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Self.cobaltBlue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Self.cobaltBlue.opacity(0.12), in: Capsule())
                }
            }

            VStack(spacing: 8) {
                levelMeterRow(
                    label: "原声电平",
                    db: recorder.rawDB,
                    tint: Color.secondary
                )
                levelMeterRow(
                    label: "增强提亮",
                    db: recorder.enhancedDB,
                    tint: recorder.rawDB < -27.5 && recorder.appliedBoostDB >= 6.0 ? Self.amberOrange : Self.mintGreen
                )
            }
            .padding(10)
            .background(Color(uiColor: .tertiarySystemFill).opacity(0.55), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                Picker("拾音模式", selection: Binding(
                    get: { recorder.preset },
                    set: { recorder.updateLiveConfig(preset: $0, sensitivity: recorder.sensitivity) }
                )) {
                    ForEach(VoiceCapturePreset.allCases) { p in
                        Text(p.shortTag).tag(p)
                    }
                }
                .pickerStyle(.segmented)

                Picker("弱声灵敏度", selection: Binding(
                    get: { recorder.sensitivity },
                    set: { recorder.updateLiveConfig(preset: recorder.preset, sensitivity: $0) }
                )) {
                    ForEach(VoiceSensitivityLevel.allCases) { s in
                        Text(s.title).tag(s)
                    }
                }
                .pickerStyle(.segmented)
            }

            if !recorder.markedTimestamps.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("重点标记：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(recorder.markedTimestamps, id: \.self) { ts in
                            Text("★ \(VoiceMemoRecord.formatClock(ts))")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Self.amberOrange)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Self.amberOrange.opacity(0.14), in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func levelMeterRow(label: String, db: Float, tint: Color) -> some View {
        let normalized = CGFloat(min(max((db + 60.0) / 52.0, 0.03), 1.0))
        return HStack(spacing: 10) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color(uiColor: .tertiarySystemFill))
                    Capsule()
                        .fill(tint)
                        .frame(width: geo.size.width * normalized)
                        .animation(.easeOut(duration: 0.12), value: normalized)
                }
            }
            .frame(height: 8)

            Text(String(format: "%.0f dB", db))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
        }
    }

    private var liveDraftCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("前台实时端侧草稿")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(VoiceOfflineTranscriber.isOnDeviceChineseReady ? "纯本地实时预览" : "待下载离线听写包")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if recorder.liveDraftLines.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("说话停顿约 1 秒后这里会滚动出现端侧草稿；如果切去微信或熄屏，会静默保留完整录音，结束时再统一精细分人转写。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
            } else {
                ForEach(recorder.liveDraftLines) { line in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(VoiceMemoRecord.formatClock(line.timestamp))
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Self.cobaltBlue)
                            if line.isSoftVoice {
                                Text(String(format: "弱声捞起 +%.0fdB", line.boostDB))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(Self.amberOrange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Self.amberOrange.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(line.text)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .tertiarySystemFill).opacity(0.55), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
                }
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private var bottomControlDock: some View {
        VStack(spacing: 8) {
            if bookmarkFlash {
                Text("已标记当前时间点，结束整理时将优先顶置到核心要点")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Self.amberOrange)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Self.amberOrange.opacity(0.15), in: Capsule())
            }

            HStack(spacing: 10) {
                Button {
                    recorder.addStarBookmark()
                    bookmarkFlash = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        bookmarkFlash = false
                    }
                } label: {
                    Label("标重点", systemImage: "star.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)
                .tint(Self.amberOrange)

                Button {
                    if recorder.isPaused {
                        recorder.resumeRecording()
                    } else {
                        recorder.pauseRecording()
                    }
                } label: {
                    Label(recorder.isPaused ? "继续" : "暂停", systemImage: recorder.isPaused ? "play.fill" : "pause.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)

                Button {
                    Task {
                        guard let finished = await recorder.finishRecording() else {
                            dismiss()
                            return
                        }
                        let newID = store.createAndProcessFromRecording(
                            tempCAFURL: finished.url,
                            preset: recorder.preset,
                            sensitivity: recorder.sensitivity,
                            bookmarks: finished.bookmarks,
                            duration: finished.duration
                        )
                        dismiss()
                        onFinishedMemo(newID)
                    }
                } label: {
                    Label("结束整理", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(Self.coralRed)
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)
        }
    }
}
