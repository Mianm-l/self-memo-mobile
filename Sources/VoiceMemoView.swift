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
    @State private var showingImporter = false
    @State private var startError: String? = nil
    @State private var onDeviceReady = VoiceOfflineTranscriber.isOnDeviceChineseReady

    private static let cobaltBlue = Color(hex: "#2563EB")
    private static let mintGreen = Color(hex: "#10B981")
    private static let amberOrange = Color(hex: "#F59E0B")
    private static let coralRed = Color(hex: "#EF4444")

    var body: some View {
        NavigationStack(path: $navPath) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if recorder.isRecording {
                        activeRecordingBanner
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
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("语音备忘")
            .searchable(text: $searchText, prompt: "搜索标题、说话人、要点或原文")
            .navigationDestination(for: UUID.self) { memoID in
                VoiceMemoDetailView(store: store, memoID: memoID)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showingSettings = true
                    } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showingImporter = true
                    } label: {
                        Label("导入音频", systemImage: "square.and.arrow.down")
                    }
                }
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
                isPresented: $showingImporter,
                allowedContentTypes: [.audio],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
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

    // MARK: - Top Cards

    private var activeRecordingBanner: some View {
        Button {
            showingRecorder = true
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(recorder.isPaused ? Self.amberOrange : Self.coralRed)
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(recorder.isPaused ? "录音已暂停 · 点击继续" : "正在录音（熄屏/切微信不中断）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("已录 \(VoiceMemoRecord.formatClock(recorder.elapsedSeconds)) · 重点标记 \(recorder.markedTimestamps.count) 处")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("展开")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Self.coralRed, in: Capsule())
            }
            .padding(12)
            .background(Self.coralRed.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Self.coralRed.opacity(0.32), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var heroControlCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    let resolvedCloud = VoiceCloudTranscriber.resolveEndpoint(settings: store.settings)
                    let cloudReady = store.settings.cloudEnabled && resolvedCloud.hasValidKeyAndURL
                    let engineReady = cloudReady || store.engineCapability.anyEngineReady || onDeviceReady
                    let statusText: String = {
                        if cloudReady {
                            return "云端+本地混合引擎就绪（\(resolvedCloud.sourceLabel)）"
                        } else if store.engineCapability.senseVoiceModelInstalled {
                            return "本地 SenseVoice 大模型就绪（纯离线）"
                        } else if store.engineCapability.modernModelInstalled {
                            return "苹果端侧大模型就绪（纯离线）"
                        } else if engineReady {
                            return store.engineCapability.senseVoiceSDKReady
                                ? "苹果分段引擎就绪（建议点设置下 SenseVoice）"
                                : "纯本地离线语音引擎就绪"
                        }
                        return "需到设置下载模型或开启听写"
                    }()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(engineReady ? Self.mintGreen : Self.amberOrange)
                            .frame(width: 8, height: 8)
                        Text(statusText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(engineReady ? Self.mintGreen : Self.amberOrange)
                    }
                    Text("默认 \(store.settings.defaultPreset.title)（\(store.settings.defaultSensitivity.title)）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    showingSettings = true
                } label: {
                    Text(store.settings.defaultPreset.shortTag)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Self.cobaltBlue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Self.cobaltBlue.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Button {
                Task { await startOrOpenRecorder() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: recorder.isRecording ? "waveform.circle.fill" : "mic.fill")
                    Text(recorder.isRecording ? "回到正在进行的录音台" : "开始手持会议录音（自动捞起小声）")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(recorder.isRecording ? Self.coralRed : Self.cobaltBlue, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(VoiceMemoFilter.allCases) { item in
                        let selected = filter == item
                        Button {
                            filter = item
                        } label: {
                            Text("\(item.rawValue) \(count(for: item))")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(selected ? Self.cobaltBlue : .secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    selected ? Self.cobaltBlue.opacity(0.14) : Color(uiColor: .tertiarySystemFill),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(selected ? Self.cobaltBlue.opacity(0.45) : .clear, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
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
                 ? "拿在手上开会沟通即可随时录音，支持熄屏不断录、弱声提亮、多人识别与纯本地提炼要点；也可从右上角导入已有音频。"
                 : "换个关键词或筛选条件试试。")
        }
        .padding(.vertical, 28)
    }

    private func memoCard(_ memo: VoiceMemoRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(memo.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Text(Self.formatShortDateTime(memo.createdAt))
                        Text("·")
                        Text(memo.formattedDuration())
                            .monospacedDigit()
                        if memo.speakers.count > 1 {
                            Text("·")
                            Text("\(memo.speakers.count) 位说话人")
                                .foregroundStyle(Self.mintGreen)
                        }
                        if !memo.resolvedFullTranscript.isEmpty {
                            Text("· \(memo.resolvedFullTranscript.count) 字")
                        }
                        if memo.sourceKind == .imported {
                            Text("· 导入")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if memo.processingState == .processing {
                    Text("整理中")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Self.cobaltBlue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Self.cobaltBlue.opacity(0.12), in: Capsule())
                } else if memo.softVoiceCount > 0 {
                    Text("弱声+\(memo.softVoiceCount)句")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Self.amberOrange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Self.amberOrange.opacity(0.14), in: Capsule())
                }
            }

            if memo.processingState == .processing, let prog = store.processingProgress[memo.id] {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        ProgressView().controlSize(.mini)
                        Text(prog.stage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: prog.fraction)
                        .tint(Self.cobaltBlue)
                }
                .padding(10)
                .background(Color(uiColor: .tertiarySystemFill).opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
            } else if !memo.keyPoints.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("提炼要点 (\(memo.keyPoints.count))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Self.cobaltBlue)
                        if memo.pendingActionCount > 0 {
                            Text("· \(memo.pendingActionCount) 项待办")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Self.amberOrange)
                        }
                    }
                    ForEach(memo.keyPoints.prefix(2)) { pt in
                        Text("• \(pt.speakerName.isEmpty ? "" : "[\(pt.speakerName)] ")\(pt.text)")
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .tertiarySystemFill).opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
            } else if !memo.statusNote.isEmpty {
                Text(memo.statusNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if !memo.speakers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(memo.speakers) { sp in
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(sp.color)
                                    .frame(width: 6, height: 6)
                                Text(sp.name)
                                    .font(.caption2.weight(.medium))
                            }
                            .foregroundStyle(sp.color)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(sp.color.opacity(0.12), in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .contextMenu {
            Button(role: .destructive) {
                store.deleteMemo(memoID: memo.id)
            } label: {
                Label("删除这条语音备忘", systemImage: "trash")
            }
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
