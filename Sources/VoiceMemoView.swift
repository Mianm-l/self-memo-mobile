import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum VoiceMemoFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case softVoice = "含弱声增强"
    case pendingActions = "待办未清"

    var id: String { rawValue }
}

/// 第 4 页签「语音备忘」主页：纯本地离线控制、手持弱声开录、外部音频导入与历史纪要列表
struct VoiceMemoView: View {
    @ObservedObject var store: VoiceMemoStore
    @StateObject private var recorder = VoiceRecorderEngine()

    @State private var navPath = NavigationPath()
    @State private var searchText = ""
    @State private var filter: VoiceMemoFilter = .all

    @State private var showingRecorder = false
    @State private var showingSettings = false
    @State private var showingAudioImporter = false
    @State private var startError: String? = nil
    @State private var onDeviceReady = VoiceOfflineTranscriber.isOnDeviceChineseReady

    private static let cobaltBlue = AppTheme.brand
    private static let mintGreen = AppTheme.success
    private static let amberOrange = AppTheme.warning
    private static let coralRed = AppTheme.danger

    var body: some View {
        NavigationStack(path: $navPath) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    voiceHeader
                    AppSearchBar(text: $searchText, placeholder: "搜索标题、说话人、要点或原文")

                    if recorder.isRecording {
                        activeRecordingBanner
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    heroControlCard

                    if filteredMemos.isEmpty {
                        emptyStateView
                    } else {
                        ForEach(filteredMemos) { memo in
                            NavigationLink(value: memo.id) {
                                memoCard(memo)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .appTabBarBottomInset()
                .animation(.snappy(duration: 0.24), value: recorder.isRecording)
            }
            .background(AppTheme.pageBackground)
            .scrollDismissesKeyboard(.interactively)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: UUID.self) { memoID in
                VoiceMemoDetailView(store: store, memoID: memoID)
            }
            .sheet(isPresented: $showingSettings, onDismiss: {
                onDeviceReady = VoiceOfflineTranscriber.isOnDeviceChineseReady
                Task { await store.refreshEngineCapability() }
            }) {
                VoiceMemoSettingsSheet(store: store)
            }
            .sheet(isPresented: $showingRecorder) {
                VoiceMemoRecorderSheet(
                    recorder: recorder,
                    store: store
                ) { newMemoID in
                    navPath.append(newMemoID)
                }
            }
            .fileImporter(
                isPresented: $showingAudioImporter,
                allowedContentTypes: [.audio],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .failure(let error):
                    store.incomingAudioError = "选择音频失败：\(error.localizedDescription)"
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let newID = store.importExternalAudio(from: url)
                    navPath.append(newID)
                }
            }
            .onAppear {
                onDeviceReady = VoiceOfflineTranscriber.isOnDeviceChineseReady
                Task { await store.refreshEngineCapability() }
                consumePendingIncomingAudio()
            }
            .onChange(of: store.pendingIncomingAudio) { _, _ in
                consumePendingIncomingAudio()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                onDeviceReady = VoiceOfflineTranscriber.isOnDeviceChineseReady
                Task { await store.refreshEngineCapability() }
            }
            .alert("无法启动录音", isPresented: Binding(
                get: { startError != nil },
                set: { if !$0 { startError = nil } }
            )) {
                Button("知道了", role: .cancel) { startError = nil }
            } message: {
                Text(startError ?? "")
            }
            .alert("音频导入失败", isPresented: Binding(
                get: { store.incomingAudioError != nil },
                set: { if !$0 { store.incomingAudioError = nil } }
            )) {
                Button("知道了", role: .cancel) { store.incomingAudioError = nil }
            } message: {
                Text(store.incomingAudioError ?? "")
            }
        }
    }

    // MARK: - Unified Compact Header

    private var voiceHeaderStatus: (text: String, color: Color) {
        let engine = engineStatusInfo
        guard engine.ready else { return ("引擎未就绪", Self.amberOrange) }
        let resolvedCloud = VoiceCloudTranscriber.resolveEndpoint()
        if store.settings.cloudEnabled && resolvedCloud.hasValidKeyAndURL {
            return ("混合引擎就绪", Self.mintGreen)
        }
        return ("离线就绪", Self.mintGreen)
    }

    /// 全站统一紧凑玻璃页头：标题 + 引擎状态胶囊 + 导入音频 / 语音设置 / 全局设置
    private var voiceHeader: some View {
        let status = voiceHeaderStatus
        return AppPageHeader(
            title: "语音备忘",
            statusText: status.text,
            statusColor: status.color
        ) {
            Button {
                showingAudioImporter = true
            } label: {
                AppHeaderIcon(systemName: "square.and.arrow.down")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("导入外部音频")

            AppHeaderToolDivider()

            Button {
                showingSettings = true
            } label: {
                AppHeaderIcon(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("语音设置")
        }
    }

    // MARK: - Top Cards

    /// 录音中 / 暂停时的精简横幅：只保留状态 + 时长/重点数 + 展开
    private var activeRecordingBanner: some View {
        let paused = recorder.isPaused
        let tint = Self.coralRed
        return Button {
            showingRecorder = true
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill((paused ? Self.amberOrange : tint).opacity(0.18))
                        .frame(width: 24, height: 24)
                    Circle()
                        .fill(paused ? Self.amberOrange : tint)
                        .frame(width: 9, height: 9)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(paused ? "录音已暂停" : "正在录音")
                        .appFont(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("已录 \(VoiceMemoRecord.formatClock(recorder.elapsedSeconds)) · 重点 \(recorder.markedTimestamps.count) 处")
                        .appFont(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Text("展开")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(tint, in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                    .strokeBorder(tint.opacity(0.22), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
        }
        .buttonStyle(VoiceMemoHomePressStyle())
        .accessibilityLabel(paused ? "录音已暂停，展开拾音台" : "正在录音，展开拾音台")
    }

    /// 引擎状态收敛成一行小字：圆点表状态、文字用次要色，不再和主录音按钮抢视觉
    private var engineStatusInfo: (text: String, ready: Bool) {
        let resolvedCloud = VoiceCloudTranscriber.resolveEndpoint()
        let cloudReady = store.settings.cloudEnabled && resolvedCloud.hasValidKeyAndURL
        let engineReady = cloudReady || store.engineCapability.anyEngineReady || onDeviceReady
        if cloudReady {
            return ("云端 + 本地混合引擎", true)
        }
        if store.engineCapability.senseVoiceModelInstalled {
            return ("本地 SenseVoice 已就绪", true)
        }
        if store.engineCapability.modernModelInstalled {
            return ("苹果端侧大模型已就绪", true)
        }
        if engineReady {
            return store.engineCapability.senseVoiceSDKReady
                ? ("苹果分段引擎就绪", true)
                : ("纯本地离线引擎就绪", true)
        }
        return ("引擎未就绪 · 请下载模型或开启听写", false)
    }

    private var heroControlCard: some View {
        let engine = engineStatusInfo
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Circle()
                    .fill(engine.ready ? Self.mintGreen : Self.amberOrange)
                    .frame(width: 7, height: 7)
                Text(engine.text)
                    .appFont(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                        .appFont(.system(size: 10, weight: .semibold))
                    Text(store.settings.defaultPreset.shortTag)
                        .appFont(.caption2.weight(.semibold))
                }
                .foregroundStyle(Self.cobaltBlue)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(AppTheme.soft(Self.cobaltBlue, opacity: 0.10), in: Capsule())
                .accessibilityLabel("当前录音预设")
            }

            Button {
                Task { await startOrOpenRecorder() }
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.2))
                            .frame(width: 38, height: 38)
                        Image(systemName: recorder.isRecording ? "waveform" : "mic.fill")
                            .appFont(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(recordButtonTitle)
                            .appFont(.headline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(recordButtonSubtitle)
                            .appFont(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .appFont(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity)
                .background(
                    LinearGradient(
                        colors: [recordButtonTint.opacity(0.90), recordButtonTint],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    in: Capsule()
                )
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5))
                .shadow(color: recordButtonTint.opacity(0.22), radius: 9, x: 0, y: 4)
            }
            .buttonStyle(VoiceMemoHomePressStyle())
            .accessibilityLabel(recordButtonTitle)

            filterChips
        }
        .appCard(padding: 14, heroWash: recorder.isRecording ? Self.coralRed : Self.cobaltBlue)
    }

    private var recordButtonTint: Color {
        recorder.isRecording ? Self.coralRed : Self.cobaltBlue
    }

    private var recordButtonTitle: String {
        guard recorder.isRecording else { return "开始录音" }
        return recorder.isPaused ? "录音已暂停" : "正在录音"
    }

    private var recordButtonSubtitle: String {
        if recorder.isRecording {
            let base = "已录 \(VoiceMemoRecord.formatClock(recorder.elapsedSeconds)) · 重点 \(recorder.markedTimestamps.count) 处"
            return recorder.isPaused ? "\(base) · 点击回到拾音台继续" : "\(base) · 点击回到拾音台"
        }
        return "\(store.settings.defaultPreset.shortTag) · \(store.settings.defaultSensitivity.shortLabel)灵敏度 · 自动捞起小声"
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(VoiceMemoFilter.allCases) { item in
                    let selected = filter == item
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            filter = item
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(item.rawValue)
                                .appFont(.caption.weight(.medium))
                            Text("\(count(for: item))")
                                .appFont(.caption2.weight(.semibold).monospacedDigit())
                                .opacity(0.72)
                        }
                        .foregroundStyle(selected ? Self.cobaltBlue : Color.secondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(
                            selected ? AppTheme.soft(Self.cobaltBlue, opacity: 0.14) : AppTheme.innerFill,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(selected ? Self.cobaltBlue.opacity(0.36) : .clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 1)
        }
    }

    // MARK: - Memo List

    private var filteredMemos: [VoiceMemoRecord] {
        let base = store.memos.filter { memo in
            switch filter {
            case .all: return true
            case .softVoice: return memo.softVoiceCount > 0
            case .pendingActions: return memo.pendingActionCount > 0
            }
        }

        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }

        return base.filter { memo in
            if memo.title.localizedCaseInsensitiveContains(q) { return true }
            if memo.speakers.contains(where: { $0.name.localizedCaseInsensitiveContains(q) }) { return true }
            if memo.keyPoints.contains(where: { $0.text.localizedCaseInsensitiveContains(q) }) { return true }
            if memo.actionItems.contains(where: { $0.title.localizedCaseInsensitiveContains(q) }) { return true }
            if memo.resolvedFullTranscript.localizedCaseInsensitiveContains(q) { return true }
            if memo.utterances.contains(where: { $0.text.localizedCaseInsensitiveContains(q) }) { return true }
            return false
        }
    }

    private func count(for filter: VoiceMemoFilter) -> Int {
        switch filter {
        case .all: return store.memos.count
        case .softVoice: return store.memos.filter { $0.softVoiceCount > 0 }.count
        case .pendingActions: return store.memos.filter { $0.pendingActionCount > 0 }.count
        }
    }

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label(
                store.memos.isEmpty ? "还没有语音备忘" : "没有匹配的纪要",
                systemImage: "waveform"
            )
        } description: {
            Text(store.memos.isEmpty
                 ? "拿在手上开会沟通即可随时录音，支持熄屏不断录、弱声提亮、多人识别与纯本地提炼要点。"
                 : "换个关键词或筛选条件试试。")
        }
        .padding(.vertical, 28)
    }

    /// 纪要卡：标题 + 时间/时长/说话人 → 提炼要点或待办摘要 → 紧凑说话人胶囊
    private func memoCard(_ memo: VoiceMemoRecord) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(memo.title)
                        .appFont(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    memoMetaLine(memo)
                }

                Spacer(minLength: 6)

                memoStatusBadge(memo)
            }

            memoPreview(memo)

            if !memo.speakers.isEmpty {
                speakerChips(memo.speakers)
            }
        }
        .appCard(
            padding: 14,
            leftStripe: memo.processingState == .processing
                ? Self.cobaltBlue
                : (memo.softVoiceCount > 0 ? Self.amberOrange : Self.cobaltBlue)
        )
        .contentShape(RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
        .contextMenu {
            Button(role: .destructive) {
                store.deleteMemo(memoID: memo.id)
            } label: {
                Label("删除这条语音备忘", systemImage: "trash")
            }
        }
    }

    private func memoMetaLine(_ memo: VoiceMemoRecord) -> some View {
        HStack(spacing: 5) {
            Text(Self.formatShortDateTime(memo.createdAt))
            Text("·")
            Text(memo.formattedDuration())
                .monospacedDigit()
            if memo.speakers.count > 1 {
                Text("·")
                Text("\(memo.speakers.count) 位说话人")
            }
            if memo.sourceKind == .imported {
                Text("·")
                Text("导入")
            }
        }
        .appFont(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    /// 状态徽标轻量化：整理中 / 弱声增强 / 待处理都走小号胶囊，不再加粗抢标题
    @ViewBuilder
    private func memoStatusBadge(_ memo: VoiceMemoRecord) -> some View {
        if memo.processingState == .processing {
            AppBadge(text: "整理中", color: Self.cobaltBlue)
        } else if memo.processingState == .needsOfflineModel || memo.processingState == .failed {
            AppBadge(text: "待处理", color: Self.amberOrange)
        } else if memo.softVoiceCount > 0 {
            AppBadge(text: "弱声 +\(memo.softVoiceCount)", color: Self.amberOrange)
        }
    }

    /// 处理中：清晰展示阶段 + 百分比 + 进度条；完成后整块收口，换回要点预览
    @ViewBuilder
    private func memoPreview(_ memo: VoiceMemoRecord) -> some View {
        if memo.processingState == .processing {
            if let prog = store.processingProgress[memo.id] {
                let fraction = min(max(prog.fraction, 0), 1)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Text(prog.stage)
                            .appFont(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text("\(Int((fraction * 100).rounded()))%")
                            .appFont(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Self.cobaltBlue)
                    }
                    ProgressView(value: fraction)
                        .tint(Self.cobaltBlue)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.soft(Self.cobaltBlue, opacity: 0.07), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("正在整理纪要…")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.soft(Self.cobaltBlue, opacity: 0.07), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
            }
        } else if !memo.keyPoints.isEmpty || !memo.actionItems.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if !memo.keyPoints.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .appFont(.system(size: 9, weight: .semibold))
                            Text("要点 \(memo.keyPoints.count)")
                                .appFont(.caption2.weight(.semibold).monospacedDigit())
                        }
                        .foregroundStyle(Self.cobaltBlue)
                    }
                    if memo.pendingActionCount > 0 {
                        Text("待办 \(memo.pendingActionCount)")
                            .appFont(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Self.amberOrange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(AppTheme.soft(Self.amberOrange, opacity: 0.12), in: Capsule())
                    } else if !memo.actionItems.isEmpty {
                        Text("待办已清")
                            .appFont(.caption2.weight(.semibold))
                            .foregroundStyle(Self.mintGreen)
                    }
                    Spacer(minLength: 0)
                }

                if let first = memo.keyPoints.first {
                    HStack(alignment: .top, spacing: 7) {
                        Circle()
                            .fill(Self.cobaltBlue)
                            .frame(width: 5, height: 5)
                            .padding(.top, 6)
                        Text(first.text)
                            .appFont(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if let pending = memo.actionItems.first(where: { !$0.isDone }) {
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: "circle")
                                .appFont(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Self.amberOrange)
                                .padding(.top, 2)
                            Text(pending.title)
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else if memo.keyPoints.count > 1 {
                        HStack(alignment: .top, spacing: 7) {
                            Circle()
                                .fill(Color.secondary.opacity(0.38))
                                .frame(width: 5, height: 5)
                                .padding(.top, 5)
                            Text(memo.keyPoints[1].text)
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else if let pending = memo.actionItems.first(where: { !$0.isDone }) ?? memo.actionItems.first {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: pending.isDone ? "checkmark.circle.fill" : "circle")
                            .appFont(.system(size: 12, weight: .semibold))
                            .foregroundStyle(pending.isDone ? Self.mintGreen : Self.amberOrange)
                            .padding(.top, 1)
                        Text(pending.title)
                            .appFont(.subheadline.weight(.medium))
                            .foregroundStyle(pending.isDone ? .secondary : .primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if memo.actionItems.count > 1 {
                        let second = memo.actionItems[1]
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: second.isDone ? "checkmark.circle.fill" : "circle")
                                .appFont(.system(size: 11, weight: .semibold))
                                .foregroundStyle(second.isDone ? Self.mintGreen : Color.secondary)
                                .padding(.top, 1)
                            Text(second.title)
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.innerFill, in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
        } else if !memo.statusNote.isEmpty {
            Text(memo.statusNote)
                .appFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .padding(.horizontal, 2)
        }
    }

    /// 说话人胶囊：统一 6pt 间距、9/4 内边距与 6pt 色点
    private func speakerChips(_ speakers: [VoiceSpeakerProfile]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(speakers) { sp in
                    HStack(spacing: 5) {
                        Circle()
                            .fill(sp.color)
                            .frame(width: 6, height: 6)
                        Text(sp.name)
                            .appFont(.caption2.weight(.medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(sp.color)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(AppTheme.soft(sp.color, opacity: 0.11), in: Capsule())
                }
            }
            .padding(.vertical, 1)
        }
    }

    // MARK: - Actions

    private func startOrOpenRecorder() async {
        if recorder.isRecording {
            showingRecorder = true
            return
        }
        let ok = await recorder.startRecording(
            preset: store.settings.defaultPreset,
            sensitivity: store.settings.defaultSensitivity,
            preferBuiltInMic: store.settings.preferBuiltInMicOverBluetooth,
            customHotwords: store.settings.customHotwords,
            wordCorrections: store.settings.wordCorrections
        )
        if ok {
            showingRecorder = true
        } else {
            startError = recorder.errorMessage ?? "无法启动录音，请检查麦克风权限"
        }
    }

    private func consumePendingIncomingAudio() {
        guard let incoming = store.pendingIncomingAudio else { return }
        store.pendingIncomingAudio = nil
        let newID = store.importExternalAudio(from: incoming.url, customTitle: incoming.originalFileName)
        try? FileManager.default.removeItem(at: incoming.url.deletingLastPathComponent())
        navPath.append(newID)
    }

    private static let shortDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    private static func formatShortDateTime(_ date: Date) -> String {
        shortDateTimeFormatter.string(from: date)
    }
}

/// 主页按钮按下反馈：轻微缩放 + 透明度，避免大面积卡片大幅跳动
private struct VoiceMemoHomePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.88 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}
