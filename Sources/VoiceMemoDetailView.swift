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
    case summary = "讲话要点与待办"
    case timeline = "多人对话时间轴"
    var id: String { rawValue }
}

/// 语音备忘录详情工作台：双音轨弱声回放、说话人合并/改名、要点提炼、多人时间轴与 Markdown 导出
struct VoiceMemoDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: VoiceMemoStore
    let memoID: UUID

    @StateObject private var player = VoiceAudioPlayerController()
    @State private var activeTab: DetailSubTab = .summary

    @State private var editingTitle = false
    @State private var titleDraft = ""
    @State private var editingSpeaker: VoiceSpeakerProfile? = nil
    @State private var editingUtterance: VoiceUtterance? = nil
    @State private var showingReprocessSheet = false
    @State private var showingNewActionSheet = false
    @State private var retranscribingUtteranceID: UUID? = nil
    @State private var toastMessage: String? = nil
    @State private var confirmDelete = false
    @State private var markdownShareURL: URL? = nil

    private static let cobaltBlue = Color(hex: "#2563EB")
    private static let mintGreen = Color(hex: "#10B981")
    private static let amberOrange = Color(hex: "#F59E0B")
    private static let coralRed = Color(hex: "#EF4444")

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
            LazyVStack(alignment: .leading, spacing: 12) {
                headerAndPlayerCard(memo)

                if memo.processingState == .processing, let progress = store.processingProgress[memo.id] {
                    processingBanner(fraction: progress.fraction, stage: progress.stage)
                } else if memo.processingState == .needsOfflineModel || memo.processingState == .failed {
                    offlineIssueBanner(memo)
                }

                Picker("详情视图", selection: $activeTab) {
                    Text(DetailSubTab.summary.rawValue).tag(DetailSubTab.summary)
                    Text("多人对话时间轴 (\(memo.utterances.count))").tag(DetailSubTab.timeline)
                }
                .pickerStyle(.segmented)

                switch activeTab {
                case .summary:
                    summaryPane(memo)
                case .timeline:
                    timelinePane(memo)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .overlay(alignment: .bottom) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.82), in: Capsule())
                    .padding(.bottom, 16)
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
                    ShareLink(item: memo.markdownSummary()) {
                        Label("分享 Markdown 文本", systemImage: "square.and.arrow.up")
                    }
                    if let mdURL = markdownShareURL {
                        ShareLink(item: mdURL) {
                            Label("分享 .md 纪要文件", systemImage: "doc.plaintext")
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
                        showingReprocessSheet = true
                    } label: {
                        Label("调高灵敏度全篇重转", systemImage: "arrow.clockwise")
                    }
                    Button {
                        store.reExtractSummary(memoID: memo.id)
                        showToast("已按当前编辑与标星重新提炼要点")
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
            markdownShareURL = store.makeTemporaryMarkdownURL(for: memo)
        }
        .alert("重命名备忘标题", isPresented: $editingTitle) {
            TextField("纪要标题", text: $titleDraft)
            Button("取消", role: .cancel) {}
            Button("保存") {
                store.updateTitle(memoID: memo.id, title: titleDraft)
                markdownShareURL = store.makeTemporaryMarkdownURL(for: memo)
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
            )
        }
        .sheet(isPresented: $showingReprocessSheet) {
            VoiceReprocessSheet(store: store, memo: memo)
        }
        .sheet(isPresented: $showingNewActionSheet) {
            VoiceNewActionSheet { title, owner, due in
                store.addManualActionItem(memoID: memo.id, title: title, ownerHint: owner, dueHint: due)
            }
        }
    }

    // MARK: - Header & Audio Player Card

    private func headerAndPlayerCard(_ memo: VoiceMemoRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(memo.title)
                        .font(.title3.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        Text(Self.formatDateTime(memo.createdAt))
                        Text("·")
                        Text(memo.formattedDuration())
                            .monospacedDigit()
                        Text("·")
                        Text(memo.preset.shortTag)
                        Text("·")
                        Text("纯本地")
                            .foregroundStyle(Self.mintGreen)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    titleDraft = memo.title
                    editingTitle = true
                } label: {
                    Image(systemName: "pencil.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            // 双音轨播放器
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    Button {
                        player.togglePlay(url: store.audioURL(for: memo, track: player.track))
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 36))
                            .foregroundStyle(Self.cobaltBlue)
                    }
                    .buttonStyle(.plain)

                    VStack(spacing: 4) {
                        Slider(
                            value: Binding(
                                get: { player.currentTime },
                                set: { player.seek(to: $0) }
                            ),
                            in: 0...max(0.1, player.duration > 0 ? player.duration : memo.duration)
                        )
                        .tint(Self.cobaltBlue)

                        HStack {
                            Text(VoiceMemoRecord.formatClock(player.currentTime))
                            Spacer()
                            Text(VoiceMemoRecord.formatClock(player.duration > 0 ? player.duration : memo.duration))
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }

                    Button {
                        player.cycleRate()
                    } label: {
                        Text(String(format: "%.2gx", player.playbackRate))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }

                Divider()

                HStack {
                    Text("回放音轨")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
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
                    .frame(width: 190)
                }

                if let err = player.errorMessage {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(Self.coralRed)
                }
            }
            .padding(12)
            .background(Color(uiColor: .tertiarySystemFill).opacity(0.6), in: RoundedRectangle(cornerRadius: 12))

            // 说话人芯片区
            if !memo.speakers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("说话人:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(memo.speakers) { sp in
                            Button {
                                editingSpeaker = sp
                            } label: {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(sp.color)
                                        .frame(width: 7, height: 7)
                                    if sp.isPriority {
                                        Image(systemName: "star.fill")
                                            .font(.system(size: 9))
                                            .foregroundStyle(Self.amberOrange)
                                    }
                                    Text(sp.name)
                                        .font(.caption.weight(.medium))
                                    Image(systemName: "pencil")
                                        .font(.system(size: 9))
                                        .opacity(0.65)
                                }
                                .foregroundStyle(sp.color)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(sp.color.opacity(0.13), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func processingBanner(fraction: Double, stage: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text(stage)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("\(Int((fraction * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: fraction)
                .tint(Self.cobaltBlue)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func offlineIssueBanner(_ memo: VoiceMemoRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(
                memo.processingState == .needsOfflineModel ? "端侧离线语言包未就绪" : "部分转写遇到问题",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Self.amberOrange)

            if !memo.statusNote.isEmpty {
                Text(memo.statusNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button("去系统设置开听写") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("重新本地转写") {
                    showingReprocessSheet = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.amberOrange.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Sub-View A: 要点与行动项

    private func summaryPane(_ memo: VoiceMemoRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !memo.keywords.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(memo.keywords, id: \.self) { kw in
                            Text("# \(kw)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Self.cobaltBlue)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Self.cobaltBlue.opacity(0.11), in: Capsule())
                        }
                    }
                }
            }

            // 核心要点 & 决策口径
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("讲话要点与结论")
                        .font(.headline)
                    Spacer()
                    Text("\(memo.keyPoints.count) 条")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                }

                if memo.keyPoints.isEmpty {
                    Text("暂无提取要点，可切到「多人对话时间轴」手动标星重点句或检查转写内容。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    ForEach(memo.keyPoints) { point in
                        let speakerColor = point.speakerID.flatMap { memo.speaker(for: $0)?.color } ?? Self.cobaltBlue
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(point.category.label)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(point.category == .decision ? Self.mintGreen : Self.cobaltBlue)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(
                                        (point.category == .decision ? Self.mintGreen : Self.cobaltBlue).opacity(0.14),
                                        in: Capsule()
                                    )

                                if !point.speakerName.isEmpty {
                                    Text(point.speakerName)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(speakerColor)
                                }

                                if point.isManualStar {
                                    Label("重点标记", systemImage: "star.fill")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(Self.amberOrange)
                                }

                                Spacer()

                                if let ts = point.timestamp {
                                    Button {
                                        player.seek(
                                            to: ts,
                                            playIfPaused: true,
                                            url: store.audioURL(for: memo, track: player.track)
                                        )
                                    } label: {
                                        Label(VoiceMemoRecord.formatClock(ts), systemImage: "play.fill")
                                            .font(.caption2.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(Self.cobaltBlue)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            Text(point.text)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .tertiarySystemFill).opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

            // 纪要内置行动项（独立在备忘内部勾选，不写入系统提醒事项）
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("行动事项清单")
                            .font(.headline)
                        Text("仅保存在本条纪要内勾选记录")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        showingNewActionSheet = true
                    } label: {
                        Label("添加", systemImage: "plus.circle.fill")
                            .font(.subheadline.weight(.medium))
                    }
                }

                if memo.actionItems.isEmpty {
                    Text("未自动检出明确行动项，可点击右上角「添加」自行记一条。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(memo.actionItems) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Button {
                                store.toggleActionItem(memoID: memo.id, itemID: item.id)
                            } label: {
                                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(item.isDone ? Self.mintGreen : Self.cobaltBlue)
                            }
                            .buttonStyle(.plain)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title)
                                    .font(.subheadline)
                                    .strikethrough(item.isDone)
                                    .foregroundStyle(item.isDone ? .secondary : .primary)
                                    .fixedSize(horizontal: false, vertical: true)

                                HStack(spacing: 8) {
                                    if !item.ownerHint.isEmpty {
                                        Text("负责：\(item.ownerHint)")
                                    }
                                    if !item.dueHint.isEmpty {
                                        Text("节点：\(item.dueHint)")
                                            .foregroundStyle(Self.amberOrange)
                                    }
                                    if let ts = item.timestamp {
                                        Button("▶ \(VoiceMemoRecord.formatClock(ts))") {
                                            player.seek(
                                                to: ts,
                                                playIfPaused: true,
                                                url: store.audioURL(for: memo, track: player.track)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .foregroundStyle(Self.cobaltBlue)
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button {
                                store.deleteActionItem(memoID: memo.id, itemID: item.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .background(Color(uiColor: .tertiarySystemFill).opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    // MARK: - Sub-View B: 多人对话时间轴

    private func timelinePane(_ memo: VoiceMemoRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("点击气泡立即定位播放；遇到虚弱轻声可点「高敏重转这句」")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 4)

            if memo.utterances.isEmpty {
                ContentUnavailableView(
                    "暂无分段记录",
                    systemImage: "text.bubble",
                    description: Text("请确认录音长度超过 0.5 秒或系统离线听写已开启")
                )
            } else {
                ForEach(memo.utterances) { utt in
                    utteranceBubble(utt, memo: memo)
                }
            }
        }
    }

    private func utteranceBubble(_ utt: VoiceUtterance, memo: VoiceMemoRecord) -> some View {
        let speaker = memo.speaker(for: utt.speakerID)
        let color = speaker?.color ?? Self.cobaltBlue
        let isCurrentlyPlaying = player.isPlaying && player.currentTime >= utt.startTime && player.currentTime <= utt.endTime + 0.3

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                Text(speaker?.name ?? "说话人")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(color)

                Text(VoiceMemoRecord.formatClock(utt.startTime))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                if utt.isSoftVoice {
                    Text(String(format: "弱声 +%.0fdB", max(6.0, utt.appliedBoostDB)))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Self.amberOrange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Self.amberOrange.opacity(0.14), in: Capsule())
                }

                Spacer()

                Button {
                    store.toggleUtteranceStar(memoID: memo.id, utteranceID: utt.id)
                } label: {
                    Image(systemName: utt.isStarred ? "star.fill" : "star")
                        .font(.caption)
                        .foregroundStyle(utt.isStarred ? Self.amberOrange : Color.secondary)
                }
                .buttonStyle(.plain)

                Button {
                    player.seek(
                        to: utt.startTime,
                        playIfPaused: true,
                        url: store.audioURL(for: memo, track: player.track)
                    )
                } label: {
                    Label(isCurrentlyPlaying ? "播放中" : "试听", systemImage: isCurrentlyPlaying ? "speaker.wave.2.fill" : "play.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isCurrentlyPlaying ? Self.mintGreen : Self.cobaltBlue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (isCurrentlyPlaying ? Self.mintGreen : Self.cobaltBlue).opacity(0.12),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }

            Text(utt.text.isEmpty ? "（未识别出清晰字词，可点下方「高敏重转这句」或用弱声增强试听后补充）" : utt.text)
                .font(.subheadline)
                .foregroundStyle(utt.text.isEmpty ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .onTapGesture {
                    player.seek(
                        to: utt.startTime,
                        playIfPaused: true,
                        url: store.audioURL(for: memo, track: player.track)
                    )
                }

            HStack(spacing: 10) {
                Text(String(format: "原始 %.0f dBFS", utt.rawRMSDB))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                if let conf = utt.confidence, conf > 0 {
                    Text("置信度 \(Int((conf * 100).rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("编辑 / 换人") {
                    editingUtterance = utt
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)

                if retranscribingUtteranceID == utt.id {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Button("高敏重转这句") {
                        retranscribingUtteranceID = utt.id
                        Task {
                            let msg = await store.retranscribeUtterance(memoID: memo.id, utteranceID: utt.id)
                            retranscribingUtteranceID = nil
                            showToast(msg ?? "已用高敏增益重新完成本句端侧转写")
                        }
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Self.cobaltBlue)
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    isCurrentlyPlaying ? Self.mintGreen : (utt.isSoftVoice ? color.opacity(0.28) : .clear),
                    lineWidth: isCurrentlyPlaying ? 1.5 : 1
                )
        )
    }

    // MARK: - Helpers

    private func syncMediaState(for memo: VoiceMemoRecord) {
        let initialTrack: VoicePlaybackTrack = store.hasAudioFile(for: memo, track: .enhanced) ? .enhanced : .raw
        player.prepareIfNeeded(url: store.audioURL(for: memo, track: initialTrack), track: initialTrack)
        markdownShareURL = store.makeTemporaryMarkdownURL(for: memo)
    }

    private func copyMarkdown(_ memo: VoiceMemoRecord) {
        UIPasteboard.general.string = memo.markdownSummary()
        showToast("已复制 Markdown 格式纪要到剪贴板")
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
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    Toggle("设为重点发言人（提炼要点优先保留）", isOn: $isPriority)
                }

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
                }
            }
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

    @State private var textDraft: String
    @State private var selectedSpeakerID: UUID

    init(store: VoiceMemoStore, memo: VoiceMemoRecord, utterance: VoiceUtterance) {
        self.store = store
        self.memo = memo
        self.utterance = utterance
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

                Section("发言文本（\(VoiceMemoRecord.formatClock(utterance.startTime))）") {
                    TextEditor(text: $textDraft)
                        .frame(minHeight: 130)
                }
            }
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
                        store.updateUtteranceText(memoID: memo.id, utteranceID: utterance.id, text: textDraft)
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

                Section("多人区分") {
                    Picker("声纹聚类灵敏度", selection: $diarization) {
                        ForEach(VoiceDiarizationSensitivity.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                }
            }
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
            }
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
