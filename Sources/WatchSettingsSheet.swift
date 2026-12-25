import SwiftUI
import UIKit

/// 「设置手表」：选哪块表、戴在哪只狗身上、自动导入开关、测试读取、重新同步、已忽略的记录、解除绑定（方案 §5.4）
struct WatchSettingsSheet: View {
    @ObservedObject var store: PetFeedingStore
    @ObservedObject var importer: HealthWorkoutImporter
    @Environment(\.dismiss) private var dismiss

    private static let coralRed = AppTheme.danger

    private var boundDevice: HealthDevice? {
        guard let sourceID = importer.binding.sourceID else { return nil }
        return importer.devices.first { $0.id == sourceID }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        devicePicker
                    } label: {
                        row("当前手表", boundDevice.map { $0.name } ?? importer.binding.sourceName.ifEmpty("未选择"))
                    }
                    Picker("戴在哪只狗身上", selection: petBinding) {
                        Text("未选择").tag(UUID?.none)
                        ForEach(store.pets) { pet in
                            Text("\(pet.species.emoji) \(pet.name)").tag(UUID?.some(pet.id))
                        }
                    }
                    Toggle("自动导入", isOn: autoImport)
                } header: {
                    Text("手表")
                } footer: {
                    Text("把表配对到手机后在手表 App 里改个名字，关掉「手腕检测」和体能训练的「自动暂停」。回到手机会自动读 Apple 健康里的训练。")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    Button {
                        importer.runTestRead()
                    } label: {
                        HStack {
                            Text("测试读取")
                            Spacer()
                            if importer.isRefreshing {
                                ProgressView()
                            } else if let count = importer.recentTestCount {
                                Text("最近 7 天 \(count) 次")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(importer.isRefreshing)
                    Button {
                        importer.refresh(force: true)
                    } label: {
                        HStack {
                            Text("重新同步手表记录")
                            Spacer()
                            if importer.isRefreshing {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(importer.isRefreshing)
                } header: {
                    Text("同步")
                } footer: {
                    Text("只重读 Apple 健康，不动忽略列表。GPS 版的表要连上手机才同步。")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    if importer.ignored.isEmpty {
                        Text("没有忽略过的记录")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(importer.ignored) { workout in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(WeightFormat.dateTime(workout.startedAt))
                                        .appFont(.subheadline)
                                    Text(WalkFormat.duration(workout.endedAt.timeIntervalSince(workout.startedAt)))
                                        .appFont(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("恢复") {
                                    importer.restoreIgnored(workout)
                                }
                                .buttonStyle(AppSecondaryPillButtonStyle(compact: true))
                            }
                        }
                    }
                } header: {
                    Text("已忽略的手表记录")
                } footer: {
                    Text("撤销或删除过的训练在这里，逐条恢复后会重新参与自动导入。")
                }
                .listRowBackground(AppTheme.cardBackground)

                if importer.devices.isEmpty {
                    if let diagnosis = importer.missingEntitlementDiagnosis {
                        Section {
                            Text(diagnosis)
                                .appFont(.subheadline)
                        }
                        .listRowBackground(AppTheme.cardBackground)
                    } else {
                        Section {
                            Text("还没有检测到手表")
                                .appFont(.subheadline)
                            Button("重新检测") {
                                importer.refresh(force: true)
                            }
                            Button("去 Apple 健康") {
                                if let url = URL(string: "x-apple-health://") {
                                    UIApplication.shared.open(url)
                                }
                            }
                        } footer: {
                            Text("健康 App 里明明有训练却查不到：到「设置 → 隐私 → 健康 → \(appDisplayName)」打开「体能训练」「锻炼路线」「心率」和「步行跑步距离」的读取权限。")
                        }
                        .listRowBackground(AppTheme.cardBackground)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        importer.unbind()
                        dismiss()
                    } label: {
                        Text("解除绑定")
                            .frame(maxWidth: .infinity)
                    }
                } footer: {
                    Text("保留已有记录，只停止后续自动导入。")
                }
                .listRowBackground(AppTheme.cardBackground)
            }
            .appFormSurface()
            .contentMargins(.bottom, 24, for: .scrollContent)
            .navigationTitle("设置手表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                importer.refresh()
            }
        }
    }

    private var devicePicker: some View {
        WatchDevicePicker(importer: importer)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
        }
    }

    private var petBinding: Binding<UUID?> {
        Binding(
            get: { importer.binding.petID },
            set: { newValue in
                importer.binding.petID = newValue
            }
        )
    }

    private var autoImport: Binding<Bool> {
        Binding(
            get: { importer.binding.autoImport },
            set: { newValue in
                importer.binding.autoImport = newValue
            }
        )
    }

    private var appDisplayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "MouseMemo"
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String {
        isEmpty ? fallback : self
    }
}

/// 选择手表：健康里出现过的训练设备，按最近训练时间倒序
private struct WatchDevicePicker: View {
    @ObservedObject var importer: HealthWorkoutImporter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if importer.devices.isEmpty {
                Text("健康里还没有出现过手表训练。在表上开一次「户外步行」再回来。")
                    .appFont(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(importer.devices) { device in
                    Button {
                        importer.selectDevice(device)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name)
                                    .foregroundStyle(.primary)
                                Text("最近一次 \(WeightFormat.dateTime(device.lastWorkoutAt)) · 近 90 天 \(device.workoutCount) 次")
                                    .appFont(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if device.id == importer.binding.sourceID {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(AppTheme.brand)
                            }
                        }
                    }
                }
            }
            if importer.isRefreshing {
                ProgressView()
            }
        }
        .appFormSurface()
        .navigationTitle("选择手表")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            importer.refresh()
        }
    }
}
