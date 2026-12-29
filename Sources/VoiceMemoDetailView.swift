import AVFoundation
import SwiftUI
import UIKit

/// 双音轨（弱声增强 / 原始录音）同步播放器，支持倍速、任意时间点跳转与无缝切轨
@MainActor
final class VoiceAudioPlayerController: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var isPlaying = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var track: VoicePlaybackTrack = .enhanced
    @Published var playbackRate: Float = 1.0
    @Published var errorMessage: String? = nil

    private var player: AVAudioPlayer?
    private var progressTask: Task<Void, Never>?
    private var loadedURL: URL?

    func prepareIfNeeded(url: URL?, track: VoicePlaybackTrack) {
        self.track = track
        guard let url else {
            stop()
            return
        }
        if loadedURL == url, player != nil { return }
        loadPlayer(url: url, resumeAt: 0, autoPlay: false)
    }

    func switchTrack(to newTrack: VoicePlaybackTrack, url: URL?) {
        let savedTime = currentTime
        let wasPlaying = isPlaying
        self.track = newTrack
        guard let url else {
            errorMessage = "当前记录缺少该音轨文件"
            return
        }
        loadPlayer(url: url, resumeAt: savedTime, autoPlay: wasPlaying)
    }

    func togglePlay(url: URL?) {
        if isPlaying {
            player?.pause()
            isPlaying = false
            progressTask?.cancel()
            return
        }
        if player == nil {
            guard let url else {
                errorMessage = "当前记录缺少该音轨文件"
                return
            }
            loadPlayer(url: url, resumeAt: currentTime, autoPlay: true)
            return
        }
        guard let player else { return }
        do {
            try activatePlaybackSession()
            player.enableRate = true
            player.rate = playbackRate
            if player.play() {
                errorMessage = nil
                isPlaying = true
                startProgressLoop()
            }
        } catch {
            errorMessage = "无法激活音频播放：\(error.localizedDescription)"
        }
    }

    func seek(to time: TimeInterval, playIfPaused: Bool = false, url: URL? = nil) {
        if player == nil, let url {
            loadPlayer(url: url, resumeAt: time, autoPlay: playIfPaused)
            return
        }
        guard let player else { return }
        let clamped = min(max(0, time), max(0, player.duration))
        player.currentTime = clamped
        currentTime = clamped
        if playIfPaused {
            do {
                try activatePlaybackSession()
                player.enableRate = true
                player.rate = playbackRate
                if player.play() {
                    isPlaying = true
                    startProgressLoop()
                }
            } catch {
                errorMessage = "播放失败：\(error.localizedDescription)"
            }
        }
    }

    func cycleRate() {
        let rates: [Float] = [1.0, 1.25, 1.5, 0.8]
        let idx = rates.firstIndex(of: playbackRate) ?? 0
        playbackRate = rates[(idx + 1) % rates.count]
        if let player {
            player.enableRate = true
            player.rate = playbackRate
        }
    }

    func stop() {
        progressTask?.cancel()
        progressTask = nil
        player?.stop()
        player = nil
        loadedURL = nil
        isPlaying = false
        currentTime = 0
    }

    private func loadPlayer(url: URL, resumeAt: TimeInterval, autoPlay: Bool) {
        progressTask?.cancel()
        player?.stop()
        errorMessage = nil

        do {
            if autoPlay {
                try activatePlaybackSession()
            }
            let newPlayer = try AVAudioPlayer(contentsOf: url)
            newPlayer.delegate = self
            newPlayer.enableRate = true
            newPlayer.rate = playbackRate
            newPlayer.prepareToPlay()
            let clamped = min(max(0, resumeAt), max(0, newPlayer.duration))
            newPlayer.currentTime = clamped
            self.player = newPlayer
            self.loadedURL = url
            self.duration = newPlayer.duration
            self.currentTime = clamped
            if autoPlay && newPlayer.play() {
                self.isPlaying = true
                startProgressLoop()
            } else {
                self.isPlaying = false
            }
        } catch {
            self.errorMessage = "音频加载失败：\(error.localizedDescription)"
            self.isPlaying = false
        }
    }

    private func activatePlaybackSession() throws {
        let session = AVAudioSession.sharedInstance()
        // .playback 自带蓝牙 A2DP 输出路由；传入 .allowBluetoothA2DP 在纯 .playback 分类下会触发 OSStatus -50
        try session.setCategory(.playback, mode: .spokenAudio, options: [])
        try session.setActive(true, options: [])
    }

    private func startProgressLoop() {
        progressTask?.cancel()
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(160))
                guard let self, let player = self.player, self.isPlaying else { break }
                self.currentTime = player.currentTime
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isPlaying = false
            self.currentTime = 0
            self.progressTask?.cancel()
        }
    }
}

private enum DetailSubTab: String, CaseIterable, Identifiable {
    case summary = "要点与待办"
    case fullText = "全文转文字"
    case timeline = "时间轴"
    var id: String { rawValue }
}

private enum FullTextDisplayMode: String, CaseIterable, Identifiable {
    case highlighted = "重点高亮"
    case plain = "纯净全文"
    var id: String { rawValue }
}

private struct WordCorrectionSuggestion: Identifiable, Equatable {
    let id = UUID()
    let wrong: String
    let right: String
}

/// 语音备忘录详情工作台：双音轨弱声回放、说话人合并/改名、要点提炼、全文转文字、错词纠偏与 Markdown 导出
struct VoiceMemoDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: VoiceMemoStore
    let memoID: UUID

    @StateObject private var player = VoiceAudioPlayerController()
    @State private var activeTab: DetailSubTab = .summary
    @State private var fullTextMode: FullTextDisplayMode = .highlighted
    @State private var fullTextSearch = ""

    @State private var editingTitle = false
    @State private var titleDraft = ""
    @State private var editingSpeaker: VoiceSpeakerProfile? = nil
    @State private var editingUtterance: VoiceUtterance? = nil
    @State private var showingFullTextEditor = false
    @State private var showingQuickReplace = false
    @State private var quickReplaceInitialWrong = ""
    @State private var suggestedCorrection: WordCorrectionSuggestion? = nil
    @State private var showingReprocessSheet = false
    @State private var showingNewActionSheet = false
    @State private var showingSettings = false
    @State private var showingExportSheet = false
    @State private var retranscribingUtteranceID: UUID? = nil
    @State private var isDownloadingModernModel = false
    @State private var isReExtractingSummary = false
    @State private var dismissedModernBanner = false
    @State private var modernBannerExpanded = false
    @State private var toastMessage: String? = nil
    @State private var confirmDelete = false
    @State private var pdfShareURL: URL? = nil

    private static let cobaltBlue = AppTheme.brand
    private static let mintGreen = AppTheme.success
    private static let amberOrange = AppTheme.warning
    private static let coralRed = AppTheme.danger

    private var memo: VoiceMemoRecord? {
        store.memos.first { $0.id == memoID }
    }

    var body: some View {
        Group {
            if let memo {
                detailScrollView(memo)
            } else {
                ContentUnavailableView("备忘已删除", systemImage: "mic.slash")
            }
        }
        .navigationTitle("纪要详情")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            player.stop()
        }
    }

    private func detailScrollView(_ memo: VoiceMemoRecord) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppTheme.sectionSpacing) {
                headerAndPlayerCard(memo)

                if memo.processingState == .processing, let progress = store.processingProgress[memo.id] {
                    processingBanner(fraction: progress.fraction, stage: progress.stage)
                } else if memo.processingState == .needsOfflineModel || memo.processingState == .failed {
                    offlineIssueBanner(memo)
                } else if shouldShowModernModelBanner(memo) {
                    modernModelUpgradeBanner(memo)
                }

                if let suggestion = suggestedCorrection {
                    correctionSuggestionBanner(suggestion, memo: memo)
                }

                Picker("详情视图", selection: $activeTab) {
                    Text("要点与待办").tag(DetailSubTab.summary)
                    Text("全文转文字").tag(DetailSubTab.fullText)
                    Text("时间轴").tag(DetailSubTab.timeline)
                }
                .pickerStyle(.segmented)
                .padding(.top, 2)

                switch activeTab {
                case .summary:
                    summaryPane(memo)
                case .fullText:
                    fullTranscriptPane(memo)
                case .timeline:
                    timelinePane(memo)
                }
            }
            .padding(.horizontal)
            .padding(.top, 10)
            .padding(.bottom, 4)
            .appTabBarBottomInset()
        }
        .background(AppTheme.pageBackground)
        .overlay(alignment: .bottom) {
            if let toastMessage {
                Text(toastMessage)
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.82), in: Capsule())
                    .padding(.bottom, AppTheme.tabBarClearance + 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    copyMarkdown(memo)
                } label: {
                    Label("复制纪要", systemImage: "doc.on.doc")
                }

                Menu {
                    Button {
                        showingExportSheet = true
                    } label: {
                        Label("导出…", systemImage: "square.and.arrow.up.on.square")
                    }
                    Button {
                        copyFullTranscript(memo)
                    } label: {
                        Label("复制全文转文字", systemImage: "text.alignleft")
                    }
                    ShareLink(item: memo.plainTextSummary()) {
                        Label("分享纯文本纪要", systemImage: "square.and.arrow.up")
                    }
                    if let pdfURL = pdfShareURL {
                        ShareLink(item: pdfURL) {
                            Label("分享 PDF 纪要文件", systemImage: "doc.richtext")
                        }
                    }
                    if let enhURL = store.audioURL(for: memo, track: .enhanced) {
                        ShareLink(item: enhURL) {
                            Label("导出增强后音频", systemImage: "waveform.path.ecg")
                        }
                    }
                    if let rawURL = store.audioURL(for: memo, track: .raw) {
                        ShareLink(item: rawURL) {
                            Label("导出原始录音", systemImage: "waveform")
                        }
                    }
                    Divider()
                    Button {
                        quickReplaceInitialWrong = ""
                        showingQuickReplace = true
                    } label: {
                        Label("批量纠错错词", systemImage: "character.textbox")
                    }
                    Button {
                        store.reapplyVocabularyAndRules(memoID: memo.id)
                        showToast("已按热词与纠错词典重新校准")
                    } label: {
                        Label("按词典校准已有文字", systemImage: "wand.and.stars")
                    }
                    Button {
                        showingReprocessSheet = true
                    } label: {
                        Label("调高灵敏度全篇重转", systemImage: "arrow.clockwise")
                    }
                    Button {
                        Task {
                            isReExtractingSummary = true
                            await store.reExtractSummaryEnhanced(memoID: memo.id)
                            isReExtractingSummary = false
                            showToast("已按当前全文与标星重新提炼要点")
                        }
                    } label: {
                        Label("重新提炼要点与行动项", systemImage: "sparkles")
                    }
                    Divider()
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Label("删除此条备忘", systemImage: "trash")
                    }
                } label: {
                    Label("更多", systemImage: "ellipsis.circle")
                }
            }
        }
        .onAppear {
            syncMediaState(for: memo)
            Task { await store.refreshEngineCapability() }
        }
        .onChange(of: memo.processingState) { _, newState in
            if newState == .ready || newState == .needsOfflineModel || newState == .failed {
                syncMediaState(for: memo)
            }
        }
        .onChange(of: memo.duration) { _, _ in
            syncMediaState(for: memo)
        }
        .onChange(of: memo.utterances.count) { _, _ in
            pdfShareURL = store.makeTemporaryPDFURL(for: memo)
        }
        .onChange(of: memo.fullTranscript) { _, _ in
            pdfShareURL = store.makeTemporaryPDFURL(for: memo)
        }
        .alert("重命名备忘标题", isPresented: $editingTitle) {
            TextField("纪要标题", text: $titleDraft)
            Button("取消", role: .cancel) {}
            Button("保存") {
                store.updateTitle(memoID: memo.id, title: titleDraft)
                pdfShareURL = store.makeTemporaryPDFURL(for: memo)
            }
        }
        .confirmationDialog("确定删除这条语音备忘？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除录音与纪要", role: .destructive) {
                player.stop()
                store.deleteMemo(memoID: memo.id)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(item: $editingSpeaker) { speaker in
            VoiceSpeakerEditorSheet(
                store: store,
                memo: memo,
                speaker: speaker
            ) { msg in
                showToast(msg)
            }
        }
        .sheet(item: $editingUtterance) { utterance in
            VoiceUtteranceEditorSheet(
                store: store,
                memo: memo,
                utterance: utterance
            ) { wrong, right in
                suggestedCorrection = WordCorrectionSuggestion(wrong: wrong, right: right)
            }
        }
        .sheet(isPresented: $showingFullTextEditor) {
            VoiceFullTranscriptEditorSheet(
                store: store,
                memo: memo
            ) { wrong, right in
                suggestedCorrection = WordCorrectionSuggestion(wrong: wrong, right: right)
            }
        }
        .sheet(isPresented: $showingQuickReplace) {
            VoiceQuickWordReplaceSheet(
                store: store,
                memo: memo,
                initialWrong: quickReplaceInitialWrong
            ) { msg in
                showToast(msg)
            }
        }
        .sheet(isPresented: $showingReprocessSheet) {
            VoiceReprocessSheet(store: store, memo: memo)
        }
        .sheet(isPresented: $showingNewActionSheet) {
            VoiceNewActionSheet { title, owner, due in
                store.addManualActionItem(memoID: memo.id, title: title, ownerHint: owner, dueHint: due)
            }
        }
        .sheet(isPresented: $showingSettings) {
            VoiceMemoSettingsSheet(store: store)
        }
        .sheet(isPresented: $showingExportSheet) {
            VoiceExportSheet(memo: memo)
        }
    }

    // MARK: - Header & Audio Player Card

    private func headerAndPlayerCard(_ memo: VoiceMemoRecord) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(memo.title)
                        .appFont(.title3.weight(.bold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 5) {
                        Text(Self.formatDateTime(memo.createdAt))
                        Text("·")
                        Text(memo.formattedDuration())
                            .monospacedDigit()
                        Text("·")
                        let badge = Self.engineBadge(for: memo.transcriberEngine)
                        Text(badge.text)
                            .foregroundStyle(badge.color)
                    }
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    titleDraft = memo.title
                    editingTitle = true
                } label: {
                    Image(systemName: "pencil.circle.fill")
                        .appFont(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重命名标题")
            }

            playerBlock(memo)

            if !memo.speakers.isEmpty {
                speakerStrip(memo)
            }
        }
        .appCard(padding: 16)
    }

    /// 紧凑播放器：播放/暂停 + 进度 + 倍速 + 音轨切换，收在同一块内嵌卡里
    private func playerBlock(_ memo: VoiceMemoRecord) -> some View {
        let totalDuration = max(0.1, player.duration > 0 ? player.duration : memo.duration)
        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    player.togglePlay(url: store.audioURL(for: memo, track: player.track))
                } label: {
                    ZStack {
                        Circle()
                            .fill(Self.cobaltBlue)
                            .frame(width: 44, height: 44)
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .appFont(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: player.isPlaying ? 0 : 1.5)
                    }
                }
                .buttonStyle(VoiceMemoDetailPressStyle())
                .accessibilityLabel(player.isPlaying ? "暂停播放" : "开始播放")

                VStack(spacing: 2) {
                    Slider(
                        value: Binding(
                            get: { player.currentTime },
                            set: { player.seek(to: $0) }
                        ),
                        in: 0...totalDuration
                    )
                    .tint(Self.cobaltBlue)

                    HStack(spacing: 4) {
                        Text(VoiceMemoRecord.formatClock(player.currentTime))
                        Spacer()
                        Text(VoiceMemoRecord.formatClock(player.duration > 0 ? player.duration : memo.duration))
                    }
                    .appFont(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                Button {
                    player.cycleRate()
                } label: {
                    Text(String(format: "%.2gx", player.playbackRate))
                        .appFont(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Self.cobaltBlue)
                        .frame(minWidth: 42)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .background(AppTheme.soft(Self.cobaltBlue, opacity: 0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换播放倍速，当前 \(String(format: "%.2gx", player.playbackRate))")
            }

            Picker("回放音轨", selection: Binding(
                get: { player.track },
                set: { newTrack in
                    player.switchTrack(to: newTrack, url: store.audioURL(for: memo, track: newTrack))
                    showToast(newTrack == .enhanced ? "已切换「弱声增强」清晰音轨" : "已切换「原始录音」音轨")
                }
            )) {
                Text("弱声增强").tag(VoicePlaybackTrack.enhanced)
                Text("原始录音").tag(VoicePlaybackTrack.raw)
            }
            .pickerStyle(.segmented)

            if let err = player.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(err)
                }
                .appFont(.caption2)
                .foregroundStyle(Self.coralRed)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(AppTheme.innerFill.opacity(0.7), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
    }

    /// 说话人标签：紧凑一行，点按改名 / 合并 / 标为重点发言人
    private func speakerStrip(_ memo: VoiceMemoRecord) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text("说话人")
                    .appFont(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 2)

                ForEach(memo.speakers) { sp in
                    Button {
                        editingSpeaker = sp
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(sp.color)
                                .frame(width: 7, height: 7)
                            if sp.isPriority {
                                Image(systemName: "star.fill")
                                    .appFont(.system(size: 9))
                                    .foregroundStyle(Self.amberOrange)
                            }
                            Text(sp.name)
                                .appFont(.caption.weight(.medium))
                                .lineLimit(1)
                            Image(systemName: "pencil")
                                .appFont(.system(size: 9, weight: .semibold))
                                .opacity(0.55)
                        }
                        .foregroundStyle(sp.color)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(AppTheme.soft(sp.color, opacity: 0.11), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 1)
        }
    }

    private func shouldShowModernModelBanner(_ memo: VoiceMemoRecord) -> Bool {
        guard memo.processingState == .ready, !dismissedModernBanner else { return false }
        guard !store.engineCapability.senseVoiceModelInstalled else { return false }
        guard !(store.settings.cloudEnabled && VoiceCloudTranscriber.resolveEndpoint().hasValidKeyAndURL) else { return false }
        return (store.engineCapability.senseVoiceSDKReady
                && (!store.engineCapability.modernModelInstalled || memo.transcriberEngine == .sfSpeechRecognizer))
            || (store.engineCapability.modernModelSupported && !store.engineCapability.modernModelInstalled)
    }

    private func processingBanner(fraction: Double, stage: String) -> some View {
        let clamped = min(max(fraction, 0), 1)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(stage)
                    .appFont(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("\(Int((clamped * 100).rounded()))%")
                    .appFont(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Self.cobaltBlue)
            }
            ProgressView(value: clamped)
                .tint(Self.cobaltBlue)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    /// 离线模型 / 转写异常按需出现，不再常驻；操作收成胶囊按钮
    private func offlineIssueBanner(_ memo: VoiceMemoRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Self.amberOrange)
                Text(memo.processingState == .needsOfflineModel ? "端侧离线语言包未就绪" : "部分转写遇到问题")
                    .appFont(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }

            if !memo.statusNote.isEmpty {
                Text(memo.statusNote)
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button("重新本地转写") {
                    showingReprocessSheet = true
                }
                .buttonStyle(VoiceMemoPrimaryCapsuleStyle(tint: Self.amberOrange))

                Button("去系统设置开听写") {
                    openAppSettings()
                }
                .buttonStyle(VoiceMemoSoftCapsuleStyle(tint: Self.amberOrange))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.soft(Self.amberOrange, opacity: 0.10), in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                .strokeBorder(Self.amberOrange.opacity(0.18), lineWidth: 1)
        )
    }

    private static func engineBadge(for engine: VoiceTranscriberEngineKind?) -> (text: String, color: Color) {
        guard let engine else {
            return ("纯本地", mintGreen)
        }
        switch engine {
        case .senseVoice:
            return ("SenseVoice 本地", mintGreen)
        case .cloudAPI:
            return ("云端大模型", cobaltBlue)
        case .speechTranscriber:
            return ("苹果大模型", mintGreen)
        case .dictationTranscriber, .sfSpeechRecognizer:
            return ("纯本地", mintGreen)
        }
    }

    /// 引擎升级提示默认收成一行，点「查看」才展开说明与下载按钮（按需呈现，不打断阅读）
    private func modernModelUpgradeBanner(_ memo: VoiceMemoRecord) -> some View {
        let canDownloadSenseVoice = store.engineCapability.senseVoiceSDKReady
        let isBusy = isDownloadingModernModel || store.senseVoiceDownloadProgress != nil
        let title = canDownloadSenseVoice ? "可升级离线引擎，提升识别完整度" : "可下载新一代端侧中文模型"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles.rectangle.stack")
                    .appFont(.subheadline)
                    .foregroundStyle(Self.cobaltBlue)
                Text(title)
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Button(modernBannerExpanded ? "收起" : "查看") {
                    withAnimation(.snappy(duration: 0.22)) {
                        modernBannerExpanded.toggle()
                    }
                }
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(Self.cobaltBlue)
                .buttonStyle(.plain)

                Button {
                    dismissedModernBanner = true
                } label: {
                    Image(systemName: "xmark")
                        .appFont(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("不再提示")
            }

            if modernBannerExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    Text(
                        canDownloadSenseVoice
                            ? "当前使用系统基础分段引擎，长录音停顿易被截断且字数偏少。下载 226MB SenseVoice 离线大模型（完全本地运行），或在设置里直接共用「宠物进食」已配置的云端 Key，可显著提升完整度。"
                            : "当前机器支持苹果官方全新离线长语音模型（仅下载系统模型，录音仍严格不出手机），升级后错词更少、全文断句更自然。"
                    )
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                    if let dl = store.senseVoiceDownloadProgress {
                        VStack(alignment: .leading, spacing: 4) {
                            ProgressView(value: min(max(dl.fraction, 0), 1))
                                .tint(Self.cobaltBlue)
                            Text(dl.status)
                                .appFont(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        if canDownloadSenseVoice {
                            Button {
                                Task { await downloadSenseVoiceAndReprocess(memo) }
                            } label: {
                                HStack(spacing: 5) {
                                    if isBusy {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .tint(.white)
                                    }
                                    Text(isBusy ? "正在下载..." : "下载 SenseVoice 并重转")
                                }
                            }
                            .buttonStyle(VoiceMemoPrimaryCapsuleStyle(tint: Self.cobaltBlue))
                            .disabled(isBusy)
                        } else if store.engineCapability.modernModelSupported {
                            Button {
                                Task { await downloadAppleModelAndReprocess(memo) }
                            } label: {
                                HStack(spacing: 5) {
                                    if isDownloadingModernModel {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .tint(.white)
                                    }
                                    Text(isDownloadingModernModel ? "正在下载..." : "下载模型并重转")
                                }
                            }
                            .buttonStyle(VoiceMemoPrimaryCapsuleStyle(tint: Self.cobaltBlue))
                            .disabled(isDownloadingModernModel)
                        }

                        Button("引擎设置") {
                            showingSettings = true
                        }
                        .buttonStyle(VoiceMemoSoftCapsuleStyle(tint: Self.cobaltBlue))
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.soft(Self.cobaltBlue, opacity: 0.07), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                .strokeBorder(Self.cobaltBlue.opacity(0.14), lineWidth: 1)
        )
    }

    private func downloadSenseVoiceAndReprocess(_ memo: VoiceMemoRecord) async {
        isDownloadingModernModel = true
        defer { isDownloadingModernModel = false }
        do {
            try await store.downloadSenseVoiceModel()
            await store.refreshEngineCapability()
            if store.engineCapability.senseVoiceModelInstalled {
                showToast("SenseVoice 离线模型已就绪，正在重转本条录音...")
                store.reprocessMemo(
                    memoID: memo.id,
                    preset: memo.preset,
                    sensitivity: memo.sensitivity,
                    diarizationSensitivity: memo.diarizationSensitivity
                )
            } else {
                showToast("暂未完成安装，请在设置页重试")
            }
        } catch {
            showToast("下载失败：\(error.localizedDescription)")
        }
    }

    private func downloadAppleModelAndReprocess(_ memo: VoiceMemoRecord) async {
        isDownloadingModernModel = true
        defer { isDownloadingModernModel = false }
        do {
            let ok = try await VoiceOfflineTranscriber.downloadModernChineseModelIfNeeded()
            await store.refreshEngineCapability()
            if ok {
                showToast("高精度模型已就绪，正在自动重转本条录音...")
                store.reprocessMemo(
                    memoID: memo.id,
                    preset: memo.preset,
                    sensitivity: memo.sensitivity,
                    diarizationSensitivity: memo.diarizationSensitivity
                )
            } else {
                showToast("暂未完成安装，请在设置页重试")
            }
        } catch {
            showToast("下载失败：\(error.localizedDescription)")
        }
    }

    private func correctionSuggestionBanner(_ suggestion: WordCorrectionSuggestion, memo: VoiceMemoRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Self.mintGreen)
                Text("检测到词错修改：「\(suggestion.wrong)」→「\(suggestion.right)」")
                    .appFont(.caption.weight(.semibold))
            }
            Text("是否把本条纪要其余位置的「\(suggestion.wrong)」一并改掉，并记住到全局自动纠错词典？")
                .appFont(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("同步改全文并记住") {
                    store.applyWordCorrection(
                        memoID: memo.id,
                        wrong: suggestion.wrong,
                        right: suggestion.right,
                        saveToSettings: true
                    )
                    suggestedCorrection = nil
                    showToast("已全局替换并记住「\(suggestion.wrong) → \(suggestion.right)」")
                }
                .buttonStyle(VoiceMemoPrimaryCapsuleStyle(tint: Self.mintGreen))

                Button("仅改本句") {
                    suggestedCorrection = nil
                }
                .buttonStyle(VoiceMemoSoftCapsuleStyle(tint: Self.mintGreen))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.soft(Self.mintGreen, opacity: 0.09), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                .strokeBorder(Self.mintGreen.opacity(0.16), lineWidth: 1)
        )
    }

    // MARK: - Sub-View A: 要点与行动项

    private func summaryPane(_ memo: VoiceMemoRecord) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.sectionSpacing) {
            if !memo.keywords.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(memo.keywords, id: \.self) { kw in
                            Text("#\(kw)")
                                .appFont(.caption.weight(.medium))
                                .foregroundStyle(Self.cobaltBlue)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(AppTheme.soft(Self.cobaltBlue, opacity: 0.10), in: Capsule())
                        }
                    }
                    .padding(.vertical, 1)
                }
            }

            keyPointsCard(memo)
            actionItemsCard(memo)
        }
    }

    private func keyPointsCard(_ memo: VoiceMemoRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("讲话要点与结论")
                    .appFont(.headline)
                Text("\(memo.keyPoints.count) 条")
                    .appFont(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(AppTheme.deviceBadge)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(AppTheme.soft(AppTheme.deviceBadge, opacity: 0.12), in: Capsule())
                Spacer(minLength: 6)
                Button {
                    Task {
                        isReExtractingSummary = true
                        await store.reExtractSummaryEnhanced(memoID: memo.id)
                        isReExtractingSummary = false
                        showToast("已重新提炼重点语句")
                    }
                } label: {
                    if isReExtractingSummary {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(height: 24)
                    } else {
                        Label("重提重点", systemImage: "sparkles")
                    }
                }
                .buttonStyle(VoiceMemoSoftCapsuleStyle(tint: Self.cobaltBlue))
                .disabled(isReExtractingSummary)
            }

            if memo.keyPoints.isEmpty {
                Text("暂无提取要点，可切到「时间轴」手动标星重点句，或检查转写内容。")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 8) {
                    ForEach(memo.keyPoints) { point in
                        keyPointRow(point, memo: memo)
                    }
                }
            }
        }
        .appCard(padding: 16)
    }

    private func keyPointRow(_ point: VoiceSummaryPoint, memo: VoiceMemoRecord) -> some View {
        let speakerColor = point.speakerID.flatMap { memo.speaker(for: $0)?.color } ?? Self.cobaltBlue
        let categoryColor: Color = point.category == .decision ? Self.mintGreen : Self.cobaltBlue
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(point.category.label)
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(categoryColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(AppTheme.soft(categoryColor, opacity: 0.13), in: Capsule())

                if !point.speakerName.isEmpty {
                    Text(point.speakerName)
                        .appFont(.caption2.weight(.semibold))
                        .foregroundStyle(speakerColor)
                        .lineLimit(1)
                }

                if point.isManualStar {
                    Image(systemName: "star.fill")
                        .appFont(.system(size: 10))
                        .foregroundStyle(Self.amberOrange)
                        .accessibilityLabel("手动重点标记")
                }

                Spacer(minLength: 4)

                if let ts = point.timestamp {
                    Button {
                        player.seek(
                            to: ts,
                            playIfPaused: true,
                            url: store.audioURL(for: memo, track: player.track)
                        )
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "play.fill")
                                .appFont(.system(size: 8, weight: .bold))
                            Text(VoiceMemoRecord.formatClock(ts))
                                .appFont(.caption2.weight(.semibold).monospacedDigit())
                        }
                        .foregroundStyle(Self.cobaltBlue)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(AppTheme.soft(Self.cobaltBlue, opacity: 0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("从 \(VoiceMemoRecord.formatClock(ts)) 试听")
                }
            }

            Text(point.text)
                .appFont(.subheadline)
                .lineSpacing(2)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.innerFill.opacity(0.65), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
    }

    private func actionItemsCard(_ memo: VoiceMemoRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("待办清单")
                            .appFont(.headline)
                        if memo.pendingActionCount > 0 {
                            Text("剩 \(memo.pendingActionCount)")
                                .appFont(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Self.amberOrange)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(AppTheme.soft(Self.amberOrange, opacity: 0.12), in: Capsule())
                        } else if !memo.actionItems.isEmpty {
                            Text("已清")
                                .appFont(.caption2.weight(.semibold))
                                .foregroundStyle(Self.mintGreen)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(AppTheme.soft(Self.mintGreen, opacity: 0.12), in: Capsule())
                        }
                    }
                    Text("仅在本条纪要内勾选，不写入提醒事项")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Button {
                    showingNewActionSheet = true
                } label: {
                    Label("添加", systemImage: "plus")
                }
                .buttonStyle(VoiceMemoSoftCapsuleStyle(tint: Self.cobaltBlue))
            }

            if memo.actionItems.isEmpty {
                Text("未自动检出明确行动项，可点右上角「添加」自行记一条。")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                VStack(spacing: 8) {
                    ForEach(memo.actionItems) { item in
                        actionItemRow(item, memo: memo)
                    }
                }
            }
        }
        .appCard(padding: 16)
    }

    private func actionItemRow(_ item: VoiceActionItem, memo: VoiceMemoRecord) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Button {
                store.toggleActionItem(memoID: memo.id, itemID: item.id)
            } label: {
                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                    .appFont(.system(size: 21, weight: .regular))
                    .foregroundStyle(item.isDone ? Self.mintGreen : Self.cobaltBlue)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.isDone ? "标记为未完成" : "标记为已完成")

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .strikethrough(item.isDone)
                    .appFont(.subheadline)
                    .foregroundStyle(item.isDone ? .secondary : .primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                if !item.ownerHint.isEmpty || !item.dueHint.isEmpty || item.timestamp != nil {
                    HStack(spacing: 8) {
                        if !item.ownerHint.isEmpty {
                            Text("负责 \(item.ownerHint)")
                        }
                        if !item.dueHint.isEmpty {
                            Text("节点 \(item.dueHint)")
                                .foregroundStyle(Self.amberOrange)
                        }
                        if let ts = item.timestamp {
                            Button {
                                player.seek(
                                    to: ts,
                                    playIfPaused: true,
                                    url: store.audioURL(for: memo, track: player.track)
                                )
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "play.fill")
                                        .appFont(.system(size: 8, weight: .bold))
                                    Text(VoiceMemoRecord.formatClock(ts))
                                        .monospacedDigit()
                                }
                                .foregroundStyle(Self.cobaltBlue)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 5)

            Spacer(minLength: 4)

            Button {
                store.deleteActionItem(memoID: memo.id, itemID: item.id)
            } label: {
                Image(systemName: "xmark")
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除待办")
        }
        .padding(.leading, 4)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(AppTheme.innerFill.opacity(0.65), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
        .opacity(item.isDone ? 0.78 : 1)
    }

    // MARK: - Sub-View B: 全文转文字

    private func fullTranscriptPane(_ memo: VoiceMemoRecord) -> some View {
        let fullText = memo.resolvedFullTranscript
        let paragraphs = fullText
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let searchQuery = fullTextSearch.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: AppTheme.sectionSpacing) {
            transcriptControlCard(memo: memo, fullText: fullText)

            if fullText.isEmpty {
                ContentUnavailableView(
                    "暂无全文转写文本",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("请确认录音中有清晰人声且端侧离线模型已就绪，可点上方「重转全篇」重试。")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } else if fullTextMode == .plain {
                VStack(alignment: .leading, spacing: 10) {
                    Text("长按文字可自由拖选复制片段；点上方「编辑全文」可直接校对")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                    Text(fullText)
                        .appFont(.subheadline)
                        .lineSpacing(6)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .appCard(padding: 16)
            } else {
                highlightedTranscriptBody(paragraphs: paragraphs, memo: memo, searchQuery: searchQuery)
            }
        }
    }

    private func transcriptControlCard(memo: VoiceMemoRecord, fullText: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("全文转文字")
                    .appFont(.headline)
                Text("共 \(fullText.count) 字")
                    .appFont(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Self.cobaltBlue)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(AppTheme.soft(Self.cobaltBlue, opacity: 0.12), in: Capsule())
                Spacer(minLength: 6)
                Picker("阅读视图", selection: $fullTextMode) {
                    ForEach(FullTextDisplayMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 152)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    actionPill("编辑全文", icon: "pencil", tint: Self.cobaltBlue) {
                        showingFullTextEditor = true
                    }
                    actionPill("替换错词", icon: "character.textbox", tint: Self.amberOrange) {
                        quickReplaceInitialWrong = ""
                        showingQuickReplace = true
                    }
                    actionPill("重转全篇", icon: "arrow.clockwise", tint: Self.cobaltBlue) {
                        showingReprocessSheet = true
                    }
                    actionPill("按词典校准", icon: "wand.and.stars", tint: Self.mintGreen) {
                        store.reapplyVocabularyAndRules(memoID: memo.id)
                        showToast("已按热词与纠错词典校准全文")
                    }
                    actionPill("复制全文", icon: "doc.on.doc", tint: AppTheme.deviceBadge) {
                        copyFullTranscript(memo)
                    }
                }
                .padding(.vertical, 1)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                TextField("在全文中搜索关键词...", text: $fullTextSearch)
                    .appFont(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !fullTextSearch.isEmpty {
                    Button {
                        fullTextSearch = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空全文搜索")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(AppTheme.innerFill.opacity(0.75), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .appCard(padding: 16)
    }

    /// 重点高亮模式：按段落成卡，段内句子统一行高与高亮边条
    private func highlightedTranscriptBody(paragraphs: [String], memo: VoiceMemoRecord, searchQuery: String) -> some View {
        let paragraphViews: [VoiceTranscriptParagraph] = paragraphs.enumerated().compactMap { pIdx, para in
            let rawSentences = VoiceSummaryExtractor.splitChineseSentences(para)
            let visible = searchQuery.isEmpty
                ? rawSentences
                : rawSentences.filter { $0.localizedCaseInsensitiveContains(searchQuery) }
            return visible.isEmpty ? nil : VoiceTranscriptParagraph(id: pIdx, sentences: visible)
        }
        let matchedCount = paragraphViews.reduce(0) { $0 + $1.sentences.count }

        return VStack(alignment: .leading, spacing: 10) {
            Text(searchQuery.isEmpty
                 ? "已自动高亮识别出的决策与要点句；点击句子试听，长按可标星、纠错或复制"
                 : "已筛选包含「\(searchQuery)」的句子，共 \(matchedCount) 句")
                .appFont(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            if paragraphViews.isEmpty {
                Text("没有找到包含该关键词的句子，换个词试试。")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
                    .appCard(padding: 16)
            } else {
                ForEach(paragraphViews) { paragraph in
                    VStack(alignment: .leading, spacing: 8) {
                        Text("第 \(paragraph.id + 1) 段")
                            .appFont(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)

                        ForEach(Array(paragraph.sentences.enumerated()), id: \.offset) { _, sentence in
                            fullTextSentenceRow(sentence, memo: memo)
                        }
                    }
                    .appCard(padding: 16)
                }
            }
        }
    }

    private func fullTextSentenceRow(_ sentence: String, memo: VoiceMemoRecord) -> some View {
        let highlight = matchedPointInfo(for: sentence, in: memo)
        let timestamp = matchingTimestamp(for: sentence, in: memo)

        let accentColor: Color? = {
            guard let highlight else { return nil }
            if highlight.isManualStar { return Self.amberOrange }
            return highlight.category == .decision ? Self.mintGreen : Self.cobaltBlue
        }()
        let isHighlighted = highlight != nil
        let highlightColor = accentColor ?? Self.cobaltBlue

        return VStack(alignment: .leading, spacing: 6) {
            if let highlight {
                HStack(spacing: 6) {
                    Text(highlight.isManualStar ? "★ 重点语句" : highlight.category.label)
                        .appFont(.caption2.weight(.semibold))
                        .foregroundStyle(highlightColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(AppTheme.soft(highlightColor, opacity: 0.13), in: Capsule())

                    if let ts = timestamp {
                        HStack(spacing: 3) {
                            Image(systemName: "play.fill")
                                .appFont(.system(size: 7, weight: .bold))
                            Text(VoiceMemoRecord.formatClock(ts))
                                .monospacedDigit()
                        }
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            Text(sentence)
                .appFont(.subheadline)
                .lineSpacing(5)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, isHighlighted ? 9 : 4)
        .padding(.horizontal, isHighlighted ? 10 : 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            highlightColor.opacity(isHighlighted ? 0.08 : 0),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(alignment: .leading) {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 2)
                    .fill(highlightColor)
                    .frame(width: 3)
                    .padding(.vertical, 6)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let ts = timestamp {
                player.seek(
                    to: ts,
                    playIfPaused: true,
                    url: store.audioURL(for: memo, track: player.track)
                )
                showToast("已定位至 \(VoiceMemoRecord.formatClock(ts)) 试听")
            }
        }
        .contextMenu {
            Button {
                store.toggleManualKeySentence(memoID: memo.id, sentence: sentence)
                showToast(highlight?.isManualStar == true ? "已取消重点语句标记" : "已标为重点语句并同步到要点")
            } label: {
                Label(
                    highlight?.isManualStar == true ? "取消重点语句标记" : "标为重点语句",
                    systemImage: highlight?.isManualStar == true ? "star.slash" : "star.fill"
                )
            }

            if let ts = timestamp {
                Button {
                    player.seek(
                        to: ts,
                        playIfPaused: true,
                        url: store.audioURL(for: memo, track: player.track)
                    )
                } label: {
                    Label("试听本句录音 (\(VoiceMemoRecord.formatClock(ts)))", systemImage: "play.fill")
                }
            }

            Button {
                quickReplaceInitialWrong = String(sentence.prefix(12))
                showingQuickReplace = true
            } label: {
                Label("纠正此处错词", systemImage: "character.textbox")
            }

            Button {
                UIPasteboard.general.string = sentence
                showToast("已复制该句")
            } label: {
                Label("复制这句", systemImage: "doc.on.doc")
            }
        }
    }

    private func actionPill(_ title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(AppTheme.soft(tint, opacity: 0.11), in: Capsule())
        }
        .buttonStyle(VoiceMemoDetailPressStyle())
    }

    private func matchedPointInfo(
        for sentence: String,
        in memo: VoiceMemoRecord
    ) -> (category: VoicePointCategory, isManualStar: Bool)? {
        let normSent = VoiceSummaryExtractor.normalizeForComparison(sentence)
        guard !normSent.isEmpty else { return nil }

        if memo.manualKeySentences.contains(where: {
            let n = VoiceSummaryExtractor.normalizeForComparison($0)
            return n == normSent || (n.count >= 6 && normSent.contains(n)) || (normSent.count >= 6 && n.contains(normSent))
        }) {
            return (.keyPoint, true)
        }

        for point in memo.keyPoints {
            let normPt = VoiceSummaryExtractor.normalizeForComparison(point.text)
            if normPt == normSent ||
                (normPt.count >= 6 && normSent.contains(normPt)) ||
                (normSent.count >= 6 && normPt.contains(normSent)) {
                return (point.category, point.isManualStar)
            }
        }
        return nil
    }

    private func matchingTimestamp(for sentence: String, in memo: VoiceMemoRecord) -> TimeInterval? {
        let clean = VoiceSummaryExtractor.normalizeForComparison(sentence)
        guard !clean.isEmpty else { return nil }
        for utt in memo.utterances {
            let u = VoiceSummaryExtractor.normalizeForComparison(utt.text)
            guard !u.isEmpty else { continue }
            if u.contains(clean) || clean.contains(u) {
                return utt.startTime
            }
            let prefix = String(clean.prefix(min(8, clean.count)))
            if prefix.count >= 4 && u.contains(prefix) {
                return utt.startTime
            }
        }
        return nil
    }

    // MARK: - Sub-View C: 多人对话时间轴

    private func timelinePane(_ memo: VoiceMemoRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !memo.utterances.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "hand.tap")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                    Text("点击气泡定位播放；长按可标星、纠错或高敏重转")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Text("共 \(memo.utterances.count) 句")
                        .appFont(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
            }

            if memo.utterances.isEmpty {
                ContentUnavailableView(
                    "暂无分段记录",
                    systemImage: "text.bubble",
                    description: Text("请确认录音长度超过 0.5 秒或系统离线听写已开启")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } else {
                VStack(spacing: 10) {
                    ForEach(memo.utterances) { utt in
                        utteranceBubble(utt, memo: memo)
                    }
                }
            }
        }
    }

    private func utteranceMetaText(_ utt: VoiceUtterance) -> String {
        var parts: [String] = [String(format: "原始 %.0f dBFS", utt.rawRMSDB)]
        if let conf = utt.confidence, conf > 0 {
            parts.append("置信度 \(Int((conf * 100).rounded()))%")
        }
        return parts.joined(separator: " · ")
    }

    private func utteranceBubble(_ utt: VoiceUtterance, memo: VoiceMemoRecord) -> some View {
        let speaker = memo.speaker(for: utt.speakerID)
        let color = speaker?.color ?? Self.cobaltBlue
        let isCurrentlyPlaying = player.isPlaying && player.currentTime >= utt.startTime && player.currentTime <= utt.endTime + 0.3
        let playTint: Color = isCurrentlyPlaying ? Self.mintGreen : Self.cobaltBlue

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                Text(speaker?.name ?? "说话人")
                    .appFont(.caption.weight(.bold))
                    .foregroundStyle(color)
                    .lineLimit(1)

                Text(VoiceMemoRecord.formatClock(utt.startTime))
                    .appFont(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                if utt.isSoftVoice {
                    Text(String(format: "弱声 +%.0fdB", max(6.0, utt.appliedBoostDB)))
                        .appFont(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Self.amberOrange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AppTheme.soft(Self.amberOrange, opacity: 0.13), in: Capsule())
                }

                Spacer(minLength: 4)

                Button {
                    store.toggleUtteranceStar(memoID: memo.id, utteranceID: utt.id)
                } label: {
                    Image(systemName: utt.isStarred ? "star.fill" : "star")
                        .appFont(.caption)
                        .foregroundStyle(utt.isStarred ? Self.amberOrange : Color.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(utt.isStarred ? "取消标星" : "标星这句")

                Button {
                    player.seek(
                        to: utt.startTime,
                        playIfPaused: true,
                        url: store.audioURL(for: memo, track: player.track)
                    )
                } label: {
                    Label(isCurrentlyPlaying ? "播放中" : "试听", systemImage: isCurrentlyPlaying ? "speaker.wave.2.fill" : "play.fill")
                        .appFont(.caption2.weight(.semibold))
                        .foregroundStyle(playTint)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(AppTheme.soft(playTint, opacity: 0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Text(utt.text.isEmpty ? "（未识别出清晰字词，可点下方「高敏重转」或用弱声增强试听后补充）" : utt.text)
                .appFont(.subheadline)
                .lineSpacing(3)
                .foregroundStyle(utt.text.isEmpty ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    player.seek(
                        to: utt.startTime,
                        playIfPaused: true,
                        url: store.audioURL(for: memo, track: player.track)
                    )
                }

            HStack(spacing: 8) {
                Text(utteranceMetaText(utt))
                    .appFont(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button("编辑") {
                    editingUtterance = utt
                }
                .buttonStyle(VoiceMemoSoftCapsuleStyle(tint: AppTheme.deviceBadge))

                if retranscribingUtteranceID == utt.id {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(height: 24)
                } else {
                    Button {
                        retranscribingUtteranceID = utt.id
                        Task {
                            let msg = await store.retranscribeUtterance(memoID: memo.id, utteranceID: utt.id)
                            retranscribingUtteranceID = nil
                            showToast(msg ?? "已用高敏增益重新完成本句端侧转写")
                        }
                    } label: {
                        Label("高敏重转", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(VoiceMemoSoftCapsuleStyle(tint: Self.cobaltBlue))
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isCurrentlyPlaying ? AppTheme.soft(Self.mintGreen, opacity: 0.05) : AppTheme.cardBackground,
            in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                .strokeBorder(
                    isCurrentlyPlaying ? Self.mintGreen.opacity(0.55) : (utt.isSoftVoice ? color.opacity(0.20) : Color.clear),
                    lineWidth: isCurrentlyPlaying ? 1.5 : 1
                )
        )
        .contextMenu {
            Button {
                store.toggleUtteranceStar(memoID: memo.id, utteranceID: utt.id)
            } label: {
                Label(utt.isStarred ? "取消标星" : "标星重点句", systemImage: utt.isStarred ? "star.slash" : "star.fill")
            }

            Button {
                player.seek(
                    to: utt.startTime,
                    playIfPaused: true,
                    url: store.audioURL(for: memo, track: player.track)
                )
            } label: {
                Label("从这句试听 (\(VoiceMemoRecord.formatClock(utt.startTime)))", systemImage: "play.fill")
            }

            Button {
                editingUtterance = utt
            } label: {
                Label("编辑 / 换人", systemImage: "square.and.pencil")
            }

            if !utt.text.isEmpty {
                Button {
                    quickReplaceInitialWrong = String(utt.text.prefix(12))
                    showingQuickReplace = true
                } label: {
                    Label("纠正此处错词", systemImage: "character.textbox")
                }
            }

            Button {
                retranscribingUtteranceID = utt.id
                Task {
                    let msg = await store.retranscribeUtterance(memoID: memo.id, utteranceID: utt.id)
                    retranscribingUtteranceID = nil
                    showToast(msg ?? "已用高敏增益重新完成本句端侧转写")
                }
            } label: {
                Label("高敏重转这句", systemImage: "arrow.clockwise")
            }

            if !utt.text.isEmpty {
                Button {
                    UIPasteboard.general.string = utt.text
                    showToast("已复制这句")
                } label: {
                    Label("复制这句", systemImage: "doc.on.doc")
                }
            }
        }
    }

    // MARK: - Helpers

    private func syncMediaState(for memo: VoiceMemoRecord) {
        let initialTrack: VoicePlaybackTrack = store.hasAudioFile(for: memo, track: .enhanced) ? .enhanced : .raw
        player.prepareIfNeeded(url: store.audioURL(for: memo, track: initialTrack), track: initialTrack)
        pdfShareURL = store.makeTemporaryPDFURL(for: memo)
    }

    private func copyMarkdown(_ memo: VoiceMemoRecord) {
        UIPasteboard.general.string = memo.markdownSummary()
        showToast("已复制 Markdown 格式纪要到剪贴板")
    }

    private func copyFullTranscript(_ memo: VoiceMemoRecord) {
        let text = memo.resolvedFullTranscript
        guard !text.isEmpty else {
            showToast("当前暂无可复制的全文文本")
            return
        }
        UIPasteboard.general.string = text
        showToast("已复制全文转文字到剪贴板")
    }

    private func showToast(_ text: String) {
        withAnimation {
            toastMessage = text
        }
        Task {
            try? await Task.sleep(for: .seconds(2.4))
            withAnimation {
                if toastMessage == text {
                    toastMessage = nil
                }
            }
        }
    }

    private func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private static func formatDateTime(_ date: Date) -> String {
        dateTimeFormatter.string(from: date)
    }
}

private struct VoiceTranscriptParagraph: Identifiable {
    let id: Int
    let sentences: [String]
}

/// 详情页胶囊主按钮（填充）
private struct VoiceMemoPrimaryCapsuleStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var tint: Color = AppTheme.brand

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(tint.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Capsule())
    }
}

/// 详情页胶囊次按钮（语义色浅底）
private struct VoiceMemoSoftCapsuleStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var tint: Color = AppTheme.brand

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(AppTheme.soft(tint, opacity: configuration.isPressed ? 0.22 : 0.11), in: Capsule())
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Capsule())
    }
}

/// 详情页轻点反馈：仅轻微缩放，不影响滚动
private struct VoiceMemoDetailPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.86 : 1)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

// MARK: - Supporting Sheets

private struct VoiceSpeakerEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: VoiceMemoStore
    let memo: VoiceMemoRecord
    let speaker: VoiceSpeakerProfile
    let onMessage: (String) -> Void

    @State private var nameText = ""
    @State private var isPriority = false
    @State private var mergeTargetID: UUID? = nil

    private let quickPresets = ["领导", "我", "产品", "研发", "客户"]

    var body: some View {
        NavigationStack {
            Form {
                Section("说话人称呼") {
                    TextField("输入称呼（如：领导、张总、我）", text: $nameText)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(quickPresets, id: \.self) { label in
                                Button(label) {
                                    nameText = label
                                }
                                .buttonStyle(AppTintedCapsuleButtonStyle())
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    Toggle("设为重点发言人（提炼要点优先保留）", isOn: $isPriority)
                }
                .listRowBackground(AppTheme.cardBackground)

                let others = memo.speakers.filter { $0.id != speaker.id }
                if !others.isEmpty {
                    Section {
                        Picker("合并为以下说话人", selection: $mergeTargetID) {
                            Text("不合并").tag(UUID?.none)
                            ForEach(others) { other in
                                Text(other.name).tag(Optional(other.id))
                            }
                        }

                        if let targetID = mergeTargetID,
                           let targetName = others.first(where: { $0.id == targetID })?.name {
                            Button("确认将「\(speaker.name)」全部发言并入「\(targetName)」", role: .destructive) {
                                store.mergeSpeaker(memoID: memo.id, sourceID: speaker.id, into: targetID)
                                onMessage("已合并说话人片段并更新要点")
                                dismiss()
                            }
                        }
                    } header: {
                        Text("声纹纠偏合并")
                    } footer: {
                        Text("当同一位领导因距离或音量变化被拆成两个编号时，可在这里一键合并。")
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }
            }
            .appFormSurface()
            .navigationTitle("编辑说话人")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        store.renameSpeaker(memoID: memo.id, speakerID: speaker.id, newName: nameText)
                        if isPriority != speaker.isPriority {
                            store.togglePrioritySpeaker(memoID: memo.id, speakerID: speaker.id)
                        }
                        onMessage("已更新说话人信息")
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(nameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                nameText = speaker.name
                isPriority = speaker.isPriority
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct VoiceUtteranceEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: VoiceMemoStore
    let memo: VoiceMemoRecord
    let utterance: VoiceUtterance
    let onSuggestedRule: (String, String) -> Void

    @State private var textDraft: String
    @State private var selectedSpeakerID: UUID

    init(
        store: VoiceMemoStore,
        memo: VoiceMemoRecord,
        utterance: VoiceUtterance,
        onSuggestedRule: @escaping (String, String) -> Void
    ) {
        self.store = store
        self.memo = memo
        self.utterance = utterance
        self.onSuggestedRule = onSuggestedRule
        _textDraft = State(initialValue: utterance.text)
        _selectedSpeakerID = State(initialValue: utterance.speakerID)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("归属说话人") {
                    Picker("说话人", selection: $selectedSpeakerID) {
                        ForEach(memo.speakers) { sp in
                            Text(sp.name).tag(sp.id)
                        }
                    }
                }
                .listRowBackground(AppTheme.cardBackground)

                Section("发言文本（\(VoiceMemoRecord.formatClock(utterance.startTime))）") {
                    TextEditor(text: $textDraft)
                        .frame(minHeight: 130)
                }
                .listRowBackground(AppTheme.cardBackground)
            }
            .appFormSurface()
            .navigationTitle("校对本段发言")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        if selectedSpeakerID != utterance.speakerID {
                            store.reassignUtteranceSpeaker(memoID: memo.id, utteranceID: utterance.id, speakerID: selectedSpeakerID)
                        }
                        let suggestion = VoiceTranscriptCorrector.detectSuggestedCorrectionRule(
                            oldText: utterance.text,
                            newText: textDraft
                        )
                        store.updateUtteranceText(memoID: memo.id, utteranceID: utterance.id, text: textDraft)
                        if let suggestion {
                            onSuggestedRule(suggestion.wrong, suggestion.right)
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                textDraft = utterance.text
                selectedSpeakerID = utterance.speakerID
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct VoiceFullTranscriptEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: VoiceMemoStore
    let memo: VoiceMemoRecord
    let onSuggestedRule: (String, String) -> Void

    @State private var draftText = ""
    @State private var originalText = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("修改后将自动重新提炼「讲话要点与结论」")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("整理断句排版") {
                        draftText = VoiceTranscriptCorrector.formatFullTranscriptParagraphs(draftText)
                    }
                    .appFont(.caption.weight(.semibold))
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(AppTheme.cardBackground)

                TextEditor(text: $draftText)
                    .appFont(.body)
                    .padding(12)
            }
            .navigationTitle("编辑全文转文字")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        let suggestion = VoiceTranscriptCorrector.detectSuggestedCorrectionRule(
                            oldText: originalText,
                            newText: draftText
                        )
                        store.updateFullTranscript(memoID: memo.id, text: draftText)
                        if let suggestion {
                            onSuggestedRule(suggestion.wrong, suggestion.right)
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                let text = memo.resolvedFullTranscript
                originalText = text
                draftText = text
            }
        }
    }
}

private struct VoiceQuickWordReplaceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: VoiceMemoStore
    let memo: VoiceMemoRecord
    let initialWrong: String
    let onMessage: (String) -> Void

    @State private var wrongText = ""
    @State private var rightText = ""
    @State private var saveToGlobal = true

    private var matchCount: Int {
        let w = wrongText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty else { return 0 }
        let fullHits = memo.resolvedFullTranscript.components(separatedBy: w).count - 1
        let uttHits = memo.utterances.reduce(0) { $0 + max(0, $1.text.components(separatedBy: w).count - 1) }
        return max(fullHits, uttHits)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("替换错词") {
                    TextField("输入识别错的词（如：玉算、章总）", text: $wrongText)
                        .textInputAutocapitalization(.never)
                    TextField("替换为正确词（如：预算、张总）", text: $rightText)
                        .textInputAutocapitalization(.never)

                    if !wrongText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("当前纪要内共命中 \(matchCount) 处")
                            .appFont(.caption)
                            .foregroundStyle(matchCount > 0 ? AppTheme.success : .secondary)
                    }
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    Toggle("同时记住到全局「错词 → 正词」词典", isOn: $saveToGlobal)
                } footer: {
                    Text("开启后，后续新录音出现同样错词也会自动纠偏。")
                }
                .listRowBackground(AppTheme.cardBackground)
            }
            .appFormSurface()
            .navigationTitle("批量纠错错词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("应用替换") {
                        let w = wrongText.trimmingCharacters(in: .whitespacesAndNewlines)
                        let r = rightText.trimmingCharacters(in: .whitespacesAndNewlines)
                        store.applyWordCorrection(memoID: memo.id, wrong: w, right: r, saveToSettings: saveToGlobal)
                        onMessage("已完成替换「\(w) → \(r)」")
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(
                        wrongText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        rightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        wrongText.trimmingCharacters(in: .whitespacesAndNewlines) == rightText.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                }
            }
            .onAppear {
                wrongText = initialWrong
            }
        }
        .presentationDetents([.medium])
    }
}

private struct VoiceReprocessSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: VoiceMemoStore
    let memo: VoiceMemoRecord

    @State private var preset: VoiceCapturePreset = .handheldSoftVoice
    @State private var sensitivity: VoiceSensitivityLevel = .strong
    @State private var diarization: VoiceDiarizationSensitivity = .balanced

    var body: some View {
        NavigationStack {
            Form {
                Section("弱声增强方案") {
                    Picker("拾音模式", selection: $preset) {
                        ForEach(VoiceCapturePreset.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    Picker("弱声捞取灵敏度", selection: $sensitivity) {
                        ForEach(VoiceSensitivityLevel.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .listRowBackground(AppTheme.cardBackground)

                Section("多人区分") {
                    Picker("声纹聚类灵敏度", selection: $diarization) {
                        ForEach(VoiceDiarizationSensitivity.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                }
                .listRowBackground(AppTheme.cardBackground)
            }
            .appFormSurface()
            .navigationTitle("全篇重新增强并转写")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("开始重转") {
                        store.reprocessMemo(
                            memoID: memo.id,
                            preset: preset,
                            sensitivity: sensitivity,
                            diarizationSensitivity: diarization
                        )
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                preset = memo.preset
                sensitivity = memo.sensitivity
                diarization = memo.diarizationSensitivity
            }
        }
        .presentationDetents([.medium])
    }
}

private struct VoiceNewActionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: (String, String, String) -> Void

    @State private var title = ""
    @State private var owner = ""
    @State private var due = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("行动项内容") {
                    TextField("例如：整理二期预算表发领导确认", text: $title)
                    TextField("负责人（可选，如：我）", text: $owner)
                    TextField("时间节点（可选，如：本周五前）", text: $due)
                }
                .listRowBackground(AppTheme.cardBackground)
            }
            .appFormSurface()
            .navigationTitle("添加备忘行动项")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        onSave(title, owner, due)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
