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
                VStack(spacing: AppTheme.sectionSpacing) {
                    timerHeroCard
                    monitorCard
                    liveDraftCard
                }
                .padding(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, 16)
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

    /// 计时 Hero 卡：状态胶囊 + 大号计时 + 输入/重点数 + 重点时间点
    private var timerHeroCard: some View {
        let paused = recorder.isPaused
        let statusColor: Color = paused ? Self.amberOrange : Self.coralRed
        return VStack(spacing: 12) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                    Text(paused ? "已暂停" : "正在录音")
                        .appFont(.caption.weight(.semibold))
                        .foregroundStyle(statusColor)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(AppTheme.soft(statusColor, opacity: 0.12), in: Capsule())

                Spacer(minLength: 6)

                Label("熄屏 / 切微信不断录", systemImage: "checkmark.shield.fill")
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(Self.mintGreen)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(AppTheme.soft(Self.mintGreen, opacity: 0.12), in: Capsule())
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            Text(VoiceMemoRecord.formatClock(recorder.elapsedSeconds))
                .appFont(.system(size: 58, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(paused ? Color.secondary : Self.coralRed)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
                .accessibilityLabel("已录 \(VoiceMemoRecord.formatClock(recorder.elapsedSeconds))")

            HStack(spacing: 6) {
                Image(systemName: "mic.fill")
                    .appFont(.caption2)
                Text(recorder.activeInputName)
                    .lineLimit(1)
                if !recorder.markedTimestamps.isEmpty {
                    Text("·")
                    Text("已标 \(recorder.markedTimestamps.count) 处重点")
                        .foregroundStyle(Self.amberOrange)
                        .monospacedDigit()
                }
            }
            .appFont(.caption)
            .foregroundStyle(.secondary)

            if !recorder.markedTimestamps.isEmpty {
                Divider()
                    .opacity(0.6)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(recorder.markedTimestamps, id: \.self) { ts in
                            HStack(spacing: 3) {
                                Image(systemName: "star.fill")
                                    .appFont(.system(size: 8, weight: .bold))
                                Text(VoiceMemoRecord.formatClock(ts))
                                    .appFont(.caption2.weight(.semibold).monospacedDigit())
                            }
                            .foregroundStyle(Self.amberOrange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(AppTheme.soft(Self.amberOrange, opacity: 0.12), in: Capsule())
                        }
                    }
                    .padding(.vertical, 1)
                }
            }

            if let notice = recorder.interruptionNotice {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Self.amberOrange)
                    Text(notice)
                        .appFont(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.soft(Self.amberOrange, opacity: 0.12), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
            }

            if let err = recorder.errorMessage {
                Text(err)
                    .appFont(.caption)
                    .foregroundStyle(Self.coralRed)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .appCard(padding: 16)
    }

    private var monitorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("弱声增强实时监听")
                    .appFont(.subheadline.weight(.semibold))
                Spacer(minLength: 6)
                if recorder.appliedBoostDB >= 3.0 {
                    Text(String(format: "提亮 +%.0f dB", recorder.appliedBoostDB))
                        .appFont(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Self.mintGreen)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(AppTheme.soft(Self.mintGreen, opacity: 0.12), in: Capsule())
                } else {
                    Text("Measurement 无门限")
                        .appFont(.caption2.weight(.medium))
                        .foregroundStyle(Self.cobaltBlue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(AppTheme.soft(Self.cobaltBlue, opacity: 0.10), in: Capsule())
                }
            }

            VStack(spacing: 10) {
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
            .padding(12)
            .background(AppTheme.innerFill.opacity(0.65), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))

            VStack(alignment: .leading, spacing: 10) {
                Text("拾音模式")
                    .appFont(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                Picker("拾音模式", selection: Binding(
                    get: { recorder.preset },
                    set: { recorder.updateLiveConfig(preset: $0, sensitivity: recorder.sensitivity) }
                )) {
                    ForEach(VoiceCapturePreset.allCases) { p in
                        Text(p.shortTag).tag(p)
                    }
                }
                .pickerStyle(.segmented)

                Text("弱声灵敏度")
                    .appFont(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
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
        }
        .appCard(padding: 16)
    }

    private func levelMeterRow(label: String, db: Float, tint: Color) -> some View {
        let normalized = CGFloat(min(max((db + 60.0) / 52.0, 0.03), 1.0))
        return HStack(spacing: 10) {
            Text(label)
                .appFont(.caption)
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
                .appFont(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
        }
    }

    private var liveDraftCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("实时草稿")
                    .appFont(.subheadline.weight(.semibold))
                Spacer(minLength: 6)
                Text(VoiceOfflineTranscriber.isOnDeviceChineseReady ? "纯本地实时预览" : "待下载离线听写包")
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
            }

            if recorder.liveDraftLines.isEmpty {
                Text("说话停顿约 1 秒后这里会出现端侧草稿；熄屏或切到微信时会静默保留完整录音，结束后再统一精细分人转写。")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
            } else {
                VStack(spacing: 8) {
                    ForEach(recorder.liveDraftLines) { line in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(VoiceMemoRecord.formatClock(line.timestamp))
                                    .appFont(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(Self.cobaltBlue)
                                if line.isSoftVoice {
                                    Text(String(format: "弱声捞起 +%.0fdB", line.boostDB))
                                        .appFont(.caption2.weight(.medium).monospacedDigit())
                                        .foregroundStyle(Self.amberOrange)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(AppTheme.soft(Self.amberOrange, opacity: 0.13), in: Capsule())
                                }
                            }
                            Text(line.text)
                                .appFont(.subheadline)
                                .lineSpacing(2)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.innerFill.opacity(0.65), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
                    }
                }
            }
        }
        .appCard(padding: 16)
    }

    /// 底部常驻控制条：标重点 / 暂停继续 / 结束整理，统一 48pt 高胶囊
    private var bottomControlDock: some View {
        VStack(spacing: 8) {
            if bookmarkFlash {
                Label("已标记当前时间点，整理时优先置顶到要点", systemImage: "star.fill")
                    .appFont(.caption.weight(.medium))
                    .foregroundStyle(Self.amberOrange)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(AppTheme.soft(Self.amberOrange, opacity: 0.14), in: Capsule())
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            HStack(spacing: 10) {
                Button {
                    recorder.addStarBookmark()
                    withAnimation(.snappy(duration: 0.2)) {
                        bookmarkFlash = true
                    }
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        withAnimation(.easeOut(duration: 0.2)) {
                            bookmarkFlash = false
                        }
                    }
                } label: {
                    Label("标重点", systemImage: "star.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(VoiceRecorderSoftButtonStyle(tint: Self.amberOrange))
                .accessibilityLabel("标记当前时间点为重点")

                Button {
                    if recorder.isPaused {
                        recorder.resumeRecording()
                    } else {
                        recorder.pauseRecording()
                    }
                } label: {
                    Label(recorder.isPaused ? "继续" : "暂停", systemImage: recorder.isPaused ? "play.fill" : "pause.fill")
                        .frame(minWidth: 64)
                }
                .buttonStyle(VoiceRecorderSoftButtonStyle(tint: AppTheme.deviceBadge))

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
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(VoiceRecorderPrimaryButtonStyle(tint: Self.coralRed))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Divider()
                .opacity(0.5)
        }
    }
}

/// 拾音台次按钮：语义色浅底胶囊（标重点琥珀 / 暂停冷灰）
private struct VoiceRecorderSoftButtonStyle: ButtonStyle {
    var tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(.subheadline.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 13)
            .background(AppTheme.soft(tint, opacity: configuration.isPressed ? 0.24 : 0.13), in: Capsule())
            .contentShape(Capsule())
    }
}

/// 拾音台主按钮：珊瑚红填充胶囊（结束整理）
private struct VoiceRecorderPrimaryButtonStyle: ButtonStyle {
    var tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 13)
            .background(tint.opacity(configuration.isPressed ? 0.82 : 1), in: Capsule())
            .contentShape(Capsule())
    }
}
