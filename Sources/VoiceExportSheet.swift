import SwiftUI
import UIKit

/// 语音纪要导出面板：选格式、勾选项、实时预览并分享文件
struct VoiceExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let memo: VoiceMemoRecord

    @State private var options = VoiceExportOptions()
    @State private var previewText: String = ""
    @State private var shareURL: URL?
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(VoiceExportFormat.allCases) { format in
                        Button {
                            options.format = format
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: options.format == format ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(options.format == format ? AppTheme.brand : Color.secondary)
                                    .appFont(.body)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(format.title)
                                        .appFont(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(format.subtitle)
                                        .appFont(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("导出格式")
                }

                if options.format.usesMarkdownOptions {
                    Section {
                        Toggle("要点与结论", isOn: $options.includeKeyPoints)
                        Toggle("行动事项", isOn: $options.includeActionItems)
                        Toggle("全文转文字", isOn: $options.includeFullTranscript)
                        Toggle("多人对话记录", isOn: $options.includeUtterances)
                        Toggle("显示说话人", isOn: $options.includeSpeakers)
                        Toggle("显示时间戳", isOn: $options.includeTimestamps)
                        Toggle("标注弱声句", isOn: $options.includeSoftVoiceTag)
                        Toggle("对话仅导出星标句", isOn: $options.includeStarredOnly)
                    } header: {
                        Text("内容选项")
                    }
                } else if options.format.usesUtteranceOptions {
                    Section {
                        Toggle("显示说话人", isOn: $options.includeSpeakers)
                        if options.format != .srt {
                            Toggle("显示时间戳", isOn: $options.includeTimestamps)
                        }
                        if options.format == .timestampedTranscript || options.format == .perSpeakerMarkdown {
                            Toggle("标注弱声句", isOn: $options.includeSoftVoiceTag)
                        }
                        Toggle("仅导出星标句", isOn: $options.includeStarredOnly)
                    } header: {
                        Text("内容选项")
                    }
                }

                Section {
                    if previewText.isEmpty {
                        Text(options.format == .json ? "正在生成…" : "暂无可导出的文本内容")
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(previewText)
                            .appFont(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } header: {
                    Text("预览")
                } footer: {
                    if let shareURL {
                        Text("文件名：\(shareURL.lastPathComponent)")
                    }
                }
            }
            .navigationTitle("导出纪要")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = previewText
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.6))
                            copied = false
                        }
                    } label: {
                        Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .disabled(previewText.isEmpty)

                    if let shareURL {
                        ShareLink(item: shareURL) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .onAppear { refresh() }
            .onChange(of: options) { _, _ in refresh() }
        }
    }

    private func refresh() {
        previewText = VoiceMemoExporter.render(memo: memo, options: options)
        shareURL = VoiceMemoExporter.writeFile(memo: memo, options: options)
    }
}
