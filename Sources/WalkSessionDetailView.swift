import SwiftUI
import Charts
import PhotosUI

/// 一条遛狗记录的详情（方案 §11.2）
struct WalkSessionDetailView: View {
    @ObservedObject var store: PetFeedingStore
    let sessionID: UUID
    /// 粗估消耗用的体重和遛狗系数区间（§7.1 v3.4：已校准用后验，没校准用先验）
    var weightKg: Double
    var walkCoefficient: Double
    var walkCoefficientStd: Double

    @Environment(\.dismiss) private var dismiss
    @State private var showEdit = false
    @State private var confirmDelete = false
    @State private var groupDeletePrompt = false
    /// 起终点隐私模糊（§11.3）：默认关，开了把起终点画成模糊圆斑
    @AppStorage("walk.route.privacyBlur") private var blurEndpoints = false
    @State private var explanation: WalkFlagExplanation?
    @State private var photoImages: [UUID: UIImage] = [:]
    @State private var photoMetadata: [UUID: WalkPhotoMetadata] = [:]
    @State private var photoPickerItem: PhotosPickerItem?
    @State private var annotatingPhoto: WalkPhotoAnnotationContext?
    @State private var viewingPhotoID: UUID?

    private static let amberOrange = AppTheme.warning
    private static let coralRed = AppTheme.danger

    private var session: WalkSession? {
        store.walkSession(id: sessionID)
    }

    private var route: WalkRoute? {
        store.route(for: sessionID)
    }

    /// 这条记录属于哪只宠物
    private var sessionPet: PetProfile? {
        guard let session else { return nil }
        return store.pets.first(where: { $0.id == session.petID })
    }

    /// 强度口径：速度分区和中高强度阈值按这只宠物的品种/年龄/体重算；找不到档案时退回成年中型犬标准
    private var intensityProfile: WalkIntensityProfile {
        WalkIntensityProfile(pet: sessionPet)
    }

    /// 粗估文案里的主语（「狗 ≈ 6–8 kcal」）：按这条记录属于谁
    private var subjectLabel: String {
        sessionPet?.species.shortLabel ?? "狗"
    }

    var body: some View {
        Group {
            if let session {
                content(session)
            } else {
                Text("这条记录已经删除")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("遛狗记录")
        .navigationBarTitleDisplayMode(.inline)
        // 编辑/删除放到右上角工具胶囊里，和其他页签的工具栏一致
        .toolbar {
            if let session {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showEdit = true
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }

                    Button(role: .destructive) {
                        if session.groupID != nil && store.walkSessions.contains(where: { $0.groupID == session.groupID && $0.id != session.id }) {
                            groupDeletePrompt = true
                        } else {
                            confirmDelete = true
                        }
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                    .tint(Self.coralRed)
                    // 确认框挂在删除按钮上：iOS 26 把它画成带箭头的气泡，挂在整个页面上会锚到页面顶部而偏移
                    .confirmationDialog("删除这条记录？", isPresented: $confirmDelete, titleVisibility: .visible) {
                        Button("删除", role: .destructive) { delete(applyToGroup: false) }
                        Button("取消", role: .cancel) {}
                    }
                    .confirmationDialog("删除同一次遛狗的全部记录？", isPresented: $groupDeletePrompt, titleVisibility: .visible) {
                        Button("全部删除", role: .destructive) { delete(applyToGroup: true) }
                        Button("只删这一条", role: .destructive) { delete(applyToGroup: false) }
                        Button("取消", role: .cancel) {}
                    }
                }
            }
        }
    }

    private func content(_ session: WalkSession) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                headerCard(session)
                extrasCard(session)
                if session.hasSpeedData {
                    if let route, let projection = WalkRouteProjection(route: route) {
                        routeCard(session, route: route, projection: projection)
                    }
                    numbersCard(session)
                    if !session.paceSplits.isEmpty {
                        paceSplitsCard(session)
                    }
                    zonesCard(session)
                    speedCurveCard(session)
                } else {
                    manualCard(session)
                    if !session.paceSplits.isEmpty {
                        paceSplitsCard(session)
                    }
                }
                flagsCard(session)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, appTabBarBottomClearance)
        }
        .background(AppTheme.pageBackground)
        .sheet(isPresented: $showEdit) {
            WalkEntrySheet(store: store, mode: .edit(session))
        }
        .sheet(item: $explanation) { item in
            WalkFlagExplanationSheet(explanation: item)
                .presentationDetents([.medium])
        }
        .sheet(item: $annotatingPhoto) { context in
            WalkPhotoAnnotationSheet(
                store: store,
                session: session,
                context: context,
                image: photoImages[context.photoID]
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .fullScreenCover(
            isPresented: Binding(
                get: { viewingPhotoID != nil },
                set: { if !$0 { viewingPhotoID = nil } }
            )
        ) {
            if let currentID = viewingPhotoID {
                WalkPhotoViewerSheet(
                    photoIDs: session.photoIDs,
                    initialPhotoID: currentID,
                    photoImages: photoImages,
                    photoMetadata: photoMetadata,
                    events: session.events,
                    onAnnotate: { targetID in
                        let meta = photoMetadata[targetID] ?? WalkPhotoMetadata()
                        viewingPhotoID = nil
                        annotatingPhoto = WalkPhotoAnnotationContext(
                            photoID: targetID,
                            metadata: meta,
                            isNewlyAdded: false
                        )
                    }
                )
            }
        }
        .onAppear {
            loadPhotos(session.photoIDs)
        }
        .onChange(of: session.photoIDs) { _, ids in
            loadPhotos(ids)
        }
        .onChange(of: photoPickerItem) { _, item in
            handlePhotoPick(item, sessionID: session.id)
        }
    }

    // MARK: 如厕与照片

    /// 如厕次数/时间与照片：照片可补加、删除；如厕次数在编辑里调整
    private func extrasCard(_ session: WalkSession) -> some View {
        card(title: "如厕与照片") {
            HStack(spacing: 8) {
                extraCountChip(kind: .pee, count: session.peeCount)
                extraCountChip(kind: .poop, count: session.poopCount)
                Spacer(minLength: 0)
                if !session.events.isEmpty {
                    Text("次数可在编辑里调整")
                        .appFont(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            if !session.events.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(session.events.sorted { $0.timestamp < $1.timestamp }) { event in
                        HStack(spacing: 6) {
                            Text(event.kind.emoji)
                                .appFont(.caption)
                            Text(event.kind.label)
                                .appFont(.caption.weight(.semibold))
                            if let consistency = event.consistency {
                                let color: Color = {
                                    switch consistency {
                                    case .hard: return AppTheme.success
                                    case .soft: return AppTheme.warning
                                    case .watery: return AppTheme.danger
                                    }
                                }()
                                Text(consistency.label)
                                    .appFont(.caption2.weight(.semibold))
                                    .foregroundStyle(color)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(AppTheme.soft(color, opacity: 0.14), in: Capsule())
                            }
                            Text(WalkFormat.time(event.timestamp))
                                .appFont(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            if event.latitude != nil {
                                Image(systemName: "mappin")
                                    .appFont(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            if let linkedPhotoID = event.photoID, session.photoIDs.contains(linkedPhotoID) {
                                Button {
                                    viewingPhotoID = linkedPhotoID
                                } label: {
                                    Image(systemName: "photo")
                                        .appFont(.caption2)
                                        .foregroundStyle(AppTheme.brand)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            Divider()
            photosRow(session)
        }
    }

    private func extraCountChip(kind: WalkEventKind, count: Int) -> some View {
        HStack(spacing: 4) {
            Text(kind.emoji)
                .appFont(.caption)
            Text("\(kind.label) \(count) 次")
                .appFont(.caption.weight(.semibold).monospacedDigit())
        }
        .foregroundStyle(count > 0 ? Color.primary : Color.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            count > 0 ? AppTheme.soft(AppTheme.warning, opacity: 0.14) : AppTheme.innerFill,
            in: Capsule()
        )
    }

    private func photosRow(_ session: WalkSession) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("照片 \(session.photoIDs.count)")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                PhotosPicker(selection: $photoPickerItem, matching: .images) {
                    Label("添加照片", systemImage: "photo.badge.plus")
                        .appFont(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.brand)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(AppTheme.soft(AppTheme.brand, opacity: 0.12), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            if session.photoIDs.isEmpty {
                Text("这次没有照片。")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(session.photoIDs, id: \.self) { photoID in
                            photoThumb(photoID: photoID, session: session)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func photoThumb(photoID: UUID, session: WalkSession) -> some View {
        let linkedEvent = session.events.first(where: { $0.photoID == photoID })
        let capturedAt = photoMetadata[photoID]?.capturedAt
        VStack(spacing: 5) {
            ZStack(alignment: .topTrailing) {
                Button {
                    viewingPhotoID = photoID
                } label: {
                    if let image = photoImages[photoID] {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 96, height: 96)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(AppTheme.innerFill)
                            .frame(width: 96, height: 96)
                            .overlay {
                                Image(systemName: "photo")
                                    .foregroundStyle(.tertiary)
                            }
                    }
                }
                .buttonStyle(.plain)

                Button {
                    store.removeWalkPhoto(photoID, from: session.id)
                    photoImages.removeValue(forKey: photoID)
                    photoMetadata.removeValue(forKey: photoID)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .appFont(.body)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.55))
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(width: 96, height: 96)

            Button {
                let meta = photoMetadata[photoID] ?? WalkPhotoMetadata()
                annotatingPhoto = WalkPhotoAnnotationContext(
                    photoID: photoID,
                    metadata: meta,
                    isNewlyAdded: false
                )
            } label: {
                if let linkedEvent {
                    HStack(spacing: 3) {
                        Text(linkedEvent.kind.emoji)
                        Text(linkedEvent.consistency?.label ?? linkedEvent.kind.label)
                            .lineLimit(1)
                    }
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(linkedEvent.kind == .pee ? AppTheme.brand : AppTheme.warning)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .background(
                        AppTheme.soft(linkedEvent.kind == .pee ? AppTheme.brand : AppTheme.warning, opacity: 0.14),
                        in: Capsule()
                    )
                } else {
                    HStack(spacing: 3) {
                        Image(systemName: "tag")
                        Text(capturedAt.map { "标注 \(WalkFormat.time($0))" } ?? "标注")
                            .lineLimit(1)
                    }
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.brand)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .background(AppTheme.soft(AppTheme.brand, opacity: 0.12), in: Capsule())
                }
            }
            .buttonStyle(.plain)
            .frame(width: 96)
        }
    }

    private func loadPhotos(_ ids: [UUID]) {
        var updatedImages = photoImages.filter { ids.contains($0.key) }
        var updatedMetadata = photoMetadata.filter { ids.contains($0.key) }
        for id in ids where updatedImages[id] == nil {
            if let data = store.walkPhotoData(for: id), let image = UIImage(data: data) {
                updatedImages[id] = image
                updatedMetadata[id] = WalkPhotoMetadata.extract(from: data)
            }
        }
        photoImages = updatedImages
        photoMetadata = updatedMetadata
    }

    private func handlePhotoPick(_ item: PhotosPickerItem?, sessionID: UUID) {
        guard let item else { return }
        Task {
            let rawData = try? await item.loadTransferable(type: Data.self)
            let extracted = rawData.map { WalkPhotoMetadata.extract(from: $0) } ?? WalkPhotoMetadata()
            let jpeg = rawData.flatMap { WalkPhotoMetadata.reencodeJPEGWithMetadata(from: $0, compressionQuality: 0.8) }
            let previewImage = jpeg.flatMap { UIImage(data: $0) }
            await MainActor.run {
                if let jpeg, let photoID = store.addWalkPhoto(jpeg, to: sessionID) {
                    if let previewImage {
                        photoImages[photoID] = previewImage
                    }
                    photoMetadata[photoID] = extracted
                    annotatingPhoto = WalkPhotoAnnotationContext(
                        photoID: photoID,
                        metadata: extracted,
                        isNewlyAdded: true
                    )
                }
                photoPickerItem = nil
            }
        }
    }

    // MARK: 卡片

    private func headerCard(_ session: WalkSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(WeightFormat.dateTime(session.startedAt))
                    .appFont(.title3.weight(.semibold))
                Spacer()
                Text(session.source.label)
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.deviceBadge)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(AppTheme.soft(AppTheme.deviceBadge), in: Capsule())
            }
            HStack(spacing: 12) {
                Label(WalkFormat.duration(session.durationSeconds()), systemImage: "clock")
                Label(WalkActivityAnalyzer.distanceText(session.effectiveDistanceM), systemImage: "figure.walk")
            }
            .appFont(.caption)
            .foregroundStyle(.secondary)
            kcalLine(session)
            if !session.note.isEmpty {
                Text(session.note)
                    .appFont(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard(heroWash: AppTheme.walkTeal)
    }

    /// 粗估消耗独立一行（§11.2/§7.1）：「狗 ≈ 6–8 kcal · 粗估，不计入热量环」；
    /// 体重拿不到时不显示数字，只留「补上体重后可估算」。点按弹解释
    @ViewBuilder
    private func kcalLine(_ session: WalkSession) -> some View {
        if let range = WalkEnergyBalance.walkKcalRange(
            distanceM: session.effectiveDistanceM,
            weightKg: weightKg,
            coefficient: walkCoefficient,
            coefficientStd: walkCoefficientStd
        ) {
            Button {
                explanation = .kcalEstimate(
                    subject: subjectLabel,
                    range: range,
                    weightKg: weightKg,
                    coefficient: walkCoefficient,
                    coefficientStd: walkCoefficientStd
                )
            } label: {
                Text("\(subjectLabel) ≈ \(WalkEnergyBalance.walkKcalText(range: range)) · 粗估，不计入热量环")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        } else {
            Text("补上体重后可估算消耗")
                .appFont(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    private func routeCard(_ session: WalkSession, route: WalkRoute, projection: WalkRouteProjection) -> some View {
        // 全程没有确认到位移（或定位没更新）时路线缩成一个点，画不出线，直接说明原因
        let hasExtent = max(projection.bounds.width, projection.bounds.height) >= WalkTrackConstants.tailMinMeters
        return VStack(alignment: .leading, spacing: 10) {
            ZStack {
                if hasExtent {
                    WalkRouteSpeedCanvas(
                        route: route,
                        speedByMinute: session.speedByMinute,
                        vehicleMinutes: Set(session.vehicleMinutes),
                        profile: intensityProfile
                    )
                    WalkRouteEndpoints(projection: projection, inset: 6, diameter: 8, blursEndpoints: blurEndpoints)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "location.slash")
                            .appFont(.title3)
                            .foregroundStyle(.tertiary)
                        Text("这次没有确认到位移，没有可画的路线")
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(height: 240)
            Text(hasExtent
                ? "约 \(WalkActivityAnalyzer.distanceText(projection.bounds.width)) × \(WalkActivityAnalyzer.distanceText(projection.bounds.height))"
                : "路线范围 0 米")
                .appFont(.caption)
                .foregroundStyle(.secondary)
            // 图例补全（§0.6 F）：灰色同时画了停留和乘车，两个都要列出，乘车用虚线样
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), alignment: .leading)], alignment: .leading, spacing: 6) {
                legendDot(WalkSpeedZone.stay.color, "停留")
                legendDot(WalkSpeedZone.sniff.color, "嗅闻")
                legendDot(WalkSpeedZone.stroll.color, "散步")
                legendDot(WalkSpeedZone.trot.color, "小跑")
                legendDot(WalkSpeedZone.sprint.color, "冲刺")
                legendDash(Color(uiColor: .systemGray), "乘车")
                legendDot(AppTheme.success, "起点")
                legendDot(AppTheme.danger, "终点")
            }
            .appFont(.caption2)
            Toggle("起终点画成模糊圆斑（隐藏精确位置）", isOn: $blurEndpoints)
                .appFont(.caption2)
        }
        .appCard()
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
        }
    }

    /// 乘车段的图例样：短虚线段，和停留的实线圆点区分
    private func legendDash(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            Rectangle()
                .fill(color)
                .frame(width: 14, height: 3)
                .mask(
                    HStack(spacing: 2) {
                        Rectangle().frame(width: 3)
                        Rectangle().frame(width: 3)
                        Rectangle().frame(width: 3)
                    }
                )
            Text(label)
        }
    }

    private func numbersCard(_ session: WalkSession) -> some View {
        // 时间账本六段（§6.3 v3.4）：加起来必须等于会话时长，替换原来的「移动/停留」两格
        let duration = session.durationSeconds()
        let zones = WalkZoneBreakdown(duration: duration, histogram: session.speedHistogram, profile: intensityProfile)
        let ledger = zones.ledger(stopSeconds: session.stopSeconds, vehicleMinutes: session.vehicleMinutes)
        return card(title: "数据") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 14) {
                numberTile("距离", WalkActivityAnalyzer.distanceText(session.effectiveDistanceM))
                numberTile("时长", WalkFormat.duration(duration))
                if let pace = session.averagePaceSecondsPerKm {
                    numberTile("平均配速", WalkFormat.pace(pace))
                }
                numberTile("有效步行", WalkFormat.clock(ledger.brisk))
                numberTile("散步", WalkFormat.clock(ledger.stroll))
                numberTile("嗅闻", WalkFormat.clock(ledger.sniff))
                numberTile("停留", WalkFormat.clock(ledger.stay))
                numberTile("其中乘车", WalkFormat.clock(ledger.ride))
                numberTile("定位丢失", WalkFormat.clock(ledger.lost))
                numberTile("停留次数", "\(session.stopCount) 次")
                numberTile("平均移动速度", session.movingSeconds > 0
                    ? String(format: "%.2f m/s", session.effectiveDistanceM / session.movingSeconds)
                    : "—")
                numberTile("峰值速度", String(format: "%.2f m/s", peakSpeedMps(session.speedHistogram)))
                if let averageHeartRate = session.averageHeartRate {
                    numberTile("平均心率", WalkFormat.heartRate(averageHeartRate))
                }
                if let maxHeartRate = session.maxHeartRate {
                    numberTile("最高心率", WalkFormat.heartRate(maxHeartRate))
                }
            }
        }
    }

    private func numberTile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .appFont(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .appFont(.body.weight(.semibold).monospacedDigit())
        }
    }

    /// 分段配速：手表训练用健康里关联的距离样本按距离切段（见 `WalkImportRules.paceSplits`），
    /// 每段给距离、用时和配速；有路线和没路线的记录都能有
    private func paceSplitsCard(_ session: WalkSession) -> some View {
        card(title: "分段配速") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(session.paceSplits.enumerated()), id: \.offset) { index, split in
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("第 \(index + 1) 段")
                                .appFont(.caption)
                            Text(WalkActivityAnalyzer.distanceText(split.distanceM))
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(split.paceSecondsPerKm.map(WalkFormat.pace) ?? "—")
                                .appFont(.body.weight(.semibold).monospacedDigit())
                            Text(Self.paceSplitSubtitle(split))
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Text(Self.paceSplitsNote(session))
                .appFont(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// 分段副行：用时，读到该段心率时附上平均心率
    private static func paceSplitSubtitle(_ split: WalkPaceSplit) -> String {
        var parts = ["用时 \(WalkFormat.clock(split.durationSeconds))"]
        if let bpm = split.averageHeartRate {
            parts.append("平均心率 \(WalkFormat.heartRate(bpm))")
        }
        return parts.joined(separator: " · ")
    }

    /// 分段说明：切段长度按分段总距离自适应，和切段时用的是同一个规则；用时按样本时间戳算、含停留；最后一段是余下距离
    private static func paceSplitsNote(_ session: WalkSession) -> String {
        let total = session.paceSplits.reduce(0) { $0 + $1.distanceM }
        let step = WalkImportRules.splitLengthMeters(totalDistanceM: total)
        let stepText = step >= 1000 ? "\(Int(step / 1000)) 公里" : "\(Int(step)) 米"
        var note = "按每 \(stepText)分段，用时按手表距离样本的时间戳算（含停留），最后一段为余下距离。"
        if session.paceSplits.contains(where: { $0.averageHeartRate != nil }) {
            note += "分段心率为该段时段内的平均值。"
        }
        return note
    }

    private func zonesCard(_ session: WalkSession) -> some View {
        let duration = session.durationSeconds()
        let profile = intensityProfile
        let zones = WalkZoneBreakdown(duration: duration, histogram: session.speedHistogram, profile: profile)
        return card(title: "速度分区") {
            WalkZoneBar(
                staySeconds: zones.stay,
                sniffSeconds: zones.sniff,
                strollSeconds: zones.stroll,
                trotSeconds: zones.trot,
                sprintSeconds: zones.sprint
            )
            VStack(alignment: .leading, spacing: 6) {
                zoneRow(.stay, zones.stay, total: duration)
                zoneRow(.sniff, zones.sniff, total: duration)
                zoneRow(.stroll, zones.stroll, total: duration)
                zoneRow(.trot, zones.trot, total: duration)
                zoneRow(.sprint, zones.sprint, total: duration)
            }
            // 分界值上界面（§0.6 D）：按这只宠物的档案调整，不再固定成人标准
            Text(profile.zoneBoundaryText)
                .appFont(.caption2)
                .foregroundStyle(.secondary)
            Text("中高强度 = 小跑 + 冲刺（≥\(WalkIntensityProfile.speedText(profile.moderateThresholdMps)) m/s）")
                .appFont(.caption2)
                .foregroundStyle(.secondary)
            Text(profile.basisText)
                .appFont(.caption2)
                .foregroundStyle(.secondary)
            Text("口径按常见体型、年龄和短鼻特征估算，不是兽医运动处方。")
                .appFont(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private func zoneRow(_ zone: WalkSpeedZone, _ seconds: Double, total: Double) -> some View {
        HStack {
            Circle().fill(zone.color).frame(width: 7, height: 7)
            Text(zone.label)
                .appFont(.caption)
            Spacer()
            Text(WalkFormat.clock(seconds))
                .appFont(.caption.monospacedDigit())
            Text(total > 0 ? WalkActivityAnalyzer.percentText(seconds / total * 100) : "—")
                .appFont(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
    }

    private func speedCurveCard(_ session: WalkSession) -> some View {
        let profile = intensityProfile
        let moderate = WalkIntensityProfile.speedText(profile.moderateThresholdMps)
        let sprint = WalkIntensityProfile.speedText(profile.sprintThresholdMps)
        return card(title: "逐分钟速度") {
            Chart {
                // 乘车段的分钟加浅灰底纹（§0.6 F），分钟区间取前后各半格；不给 y 就铺满整个绘图区
                ForEach(session.vehicleMinutes, id: \.self) { minute in
                    RectangleMark(
                        xStart: .value("乘车段起点", Double(minute) - 0.5),
                        xEnd: .value("乘车段终点", Double(minute) + 0.5)
                    )
                    .foregroundStyle(Color(uiColor: .systemGray5).opacity(0.7))
                }
                RuleMark(y: .value("阈值", profile.moderateThresholdMps))
                    .foregroundStyle(WalkSpeedZone.trot.color.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                RuleMark(y: .value("阈值", profile.sprintThresholdMps))
                    .foregroundStyle(WalkSpeedZone.sprint.color.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                ForEach(Array(session.speedByMinute.enumerated()), id: \.offset) { minute, speed in
                    LineMark(
                        x: .value("分钟", minute),
                        y: .value("速度", speed)
                    )
                    .foregroundStyle(AppTheme.brand)
                    .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.linear)
                }
            }
            .chartXAxisLabel("分钟")
            .chartYAxisLabel("m/s")
            .frame(height: 160)
            .padding(.vertical, 4)
            Text("停留和乘车路段的分钟贴着底，浅灰底纹是乘车段；两条虚线是这只宠物的中强度阈值 \(moderate) 和冲刺阈值 \(sprint) m/s。")
                .appFont(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// 补录和「无路线」的手表导入没有速度分区和路线
    private func manualCard(_ session: WalkSession) -> some View {
        card(title: "数据") {
            Text(Self.noSpeedZonesText(session))
                .appFont(.caption)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 14) {
                numberTile("距离", WalkActivityAnalyzer.distanceText(session.effectiveDistanceM))
                numberTile("时长", WalkFormat.duration(session.durationSeconds()))
                // 配速按距离和时长算，补录和无路线的手表记录也能给；手表训练和健康 App 的配速口径一致
                if let pace = session.averagePaceSecondsPerKm {
                    numberTile("平均配速", WalkFormat.pace(pace))
                }
                if let averageHeartRate = session.averageHeartRate {
                    numberTile("平均心率", WalkFormat.heartRate(averageHeartRate))
                }
                if let maxHeartRate = session.maxHeartRate {
                    numberTile("最高心率", WalkFormat.heartRate(maxHeartRate))
                }
            }
        }
    }

    /// 没有速度分区的记录，卡片里那句说明按来源给；手表记录读到心率时一并说明数据来源
    private static func noSpeedZonesText(_ session: WalkSession) -> String {
        switch session.source {
        case .manual: return "手动记录没有速度分区和路线。"
        case .appleWatch:
            return session.averageHeartRate != nil
                ? "这条手表训练没同步到路线（多半没定位上），距离、配速和心率取自手表记录。"
                : "这条手表训练没同步到路线（多半没定位上），距离和配速取自手表记录。"
        case .tracked: return "这条记录没有速度分区和路线。"
        }
    }

    private func flagsCard(_ session: WalkSession) -> some View {
        card(title: "数据标记") {
            // 标记都可点按，弹出解释（§0.6 F/G）：判定依据、影响哪些数字、怎么修正
            if slowedLater(speedByMinute: session.speedByMinute, vehicleMinutes: session.vehicleMinutes) {
                flagBadge("后半程变慢", Self.amberOrange) {
                    explanation = .slowedLater
                }
            }
            ForEach(session.flags, id: \.self) { flag in
                flagBadge(flag.label, Color.primary.opacity(0.6)) {
                    explanation = WalkFlagExplanation(flag: flag)
                }
            }
            if session.flags.isEmpty && session.source == .manual && !slowedLater(speedByMinute: session.speedByMinute, vehicleMinutes: session.vehicleMinutes) {
                Text("没有标记。点任何一个标记可以看它是什么意思、怎么修正。")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }
            if let mergedSource = session.mergedSource, let mergedDistance = session.mergedDistanceM {
                Text("已合并同时段的\(mergedSource.label)记录 · \(WalkActivityAnalyzer.distanceText(mergedDistance))")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }
            if session.manualDistanceM != nil {
                Text("距离已手动修改，原始距离 \(WalkActivityAnalyzer.distanceText(session.distanceM))")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("来源：\(session.source.label)")
                .appFont(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func flagBadge(_ text: String, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .appFont(.caption.weight(.semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(color.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func card<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .appFont(.subheadline.weight(.bold))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard(heroWash: AppTheme.walkTeal)
    }

    private func delete(applyToGroup: Bool) {
        let targets: [WalkSession] = (applyToGroup && session?.groupID != nil)
            ? store.walkSessions.filter { $0.groupID == session?.groupID }
            : [session].compactMap { $0 }
        // 走带撤销窗口的删除：记录先留底 5 秒，撤销提示在遛狗页签顶部（§11.2）
        store.deleteWalkSessionsPendingUndo(ids: targets.map(\.id))
        dismiss()
    }
}

/// 标记和粗估消耗的解释（§0.6 F/G）：判定依据、影响哪些数字、怎么修正
struct WalkFlagExplanation: Identifiable {
    var title: String
    var basis: String
    var impact: String
    var fix: String

    var id: String { title }

    /// 逐分钟曲线判出来的「后半程变慢」，不是会话上的标记
    static let slowedLater = WalkFlagExplanation(
        title: "后半程变慢",
        basis: "去掉乘车段的分钟后，后 1/3 时间的均速 ÷ 前 1/3 ≤ 0.7。",
        impact: "只是观察，不改任何数字。",
        fix: "不用修正；可以结合狗的状态和路线（比如后半程更热、更吵）判断。"
    )

    /// 粗估消耗：距离 × c × 体重，c 用先验或后验区间
    static func kcalEstimate(subject: String, range: ClosedRange<Double>, weightKg: Double, coefficient: Double, coefficientStd: Double) -> WalkFlagExplanation {
        WalkFlagExplanation(
            title: "\(subject) ≈ \(WalkEnergyBalance.walkKcalText(range: range)) · 粗估",
            basis: "距离 × 遛狗系数 × 体重。遛狗系数 c 未校准时用先验 1.1（±0.2），这只狗校准后用后验区间。",
            impact: "是狗的额外消耗，量级本来就小（2 km 对 3 kg 的狗约 5–9 kcal）。不计入热量环，也不会生成补缺口建议。",
            fix: weightKg > 0
                ? "觉得距离不准，就在编辑里改距离；体重变化后估计会跟着变。"
                : "先在档案里补上体重，才能给出估算。"
        )
    }
}

extension WalkFlagExplanation {
    /// 按标记给解释。放在扩展里写：定义在类型主体里的初始化器会把逐成员初始化器顶掉，
    /// 上面的 static 值还得用 `init(title:basis:impact:fix:)`
    init(flag: WalkSessionFlag) {
        switch flag {
        case .suspectedVehicle:
            self = WalkFlagExplanation(
                title: flag.label,
                basis: "短窗速度连续 3 秒超过 6 m/s（约 21 km/h）判为乘车；车停着的部分算停留。",
                impact: "这段不计距离、速度记 0、时间留在时长里。距离、平均移动速度、速度分区都不包含它，定位丢失之外的时长能对上。",
                fix: "觉得距离不对就在编辑里改距离；偏差大就删除后重录。"
            )
        case .poorAccuracy:
            self = WalkFlagExplanation(
                title: flag.label,
                basis: "精度超过 40 米的定位时段占比达到 30%。",
                impact: "路线可能失真，距离可能偏小或偏大。",
                fix: "开阔路线重录一次更准；也可以删除后手动补录距离。"
            )
        case .autoStopped:
            self = WalkFlagExplanation(
                title: flag.label,
                basis: "结尾连续静止 20 分钟以上被裁掉，或全程无位移、超过 3 小时自动结束。",
                impact: "结束时间取最后一次确认位移的时间，时长按这个算。",
                fix: "时长不对就删除后重新补录。"
            )
        case .recovered:
            self = WalkFlagExplanation(
                title: flag.label,
                basis: "上次记录没有正常结束（比如 App 被杀或没电），这次打开时恢复出来的。",
                impact: "结尾时间可能不准。",
                fix: "时长不对就删除后重新补录。"
            )
        case .estimatedDistance:
            self = WalkFlagExplanation(
                title: flag.label,
                basis: "补录时没填距离，按时长 × 这只狗其他记录的中位速度估出（没有记录时按 1.2 m/s）。",
                impact: "距离是估的，粗估消耗跟着偏。",
                fix: "在编辑里填上实际距离。"
            )
        case .manuallyEdited:
            self = WalkFlagExplanation(
                title: flag.label,
                basis: "开始时间、备注或距离被手动改过。",
                impact: "距离和分析都用改后的值，原始距离保留；时长锁住不能改，分区和路线才对得上。",
                fix: "要改其他字段，删除后重新记录。"
            )
        case .mergedDuplicate:
            self = WalkFlagExplanation(
                title: flag.label,
                basis: "导入时发现同时段还有手机定位或补录记录，重叠达到 60% 的并进了这条。",
                impact: "两条记录并成一条；被并那条的来源和距离记在这条记录的备注行。",
                fix: "刚导入的可以点自动导入提示条上的「撤销」拆回；更早的只能删除后重录。"
            )
        case .noRoute:
            self = WalkFlagExplanation(
                title: flag.label,
                basis: "健康里没有同步到这条训练的路线，多半是手表开练前没定位上。",
                impact: "没有路线图形和速度分区，距离、配速和心率直接用手表记的值。",
                fix: "下次开练前在表上等 GPS 定位成功再开始；这条可以删除后手动补录。"
            )
        }
    }
}

/// 标记解释弹层（§11.2）
struct WalkFlagExplanationSheet: View {
    let explanation: WalkFlagExplanation

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(explanation.title)
                    .appFont(.headline)
                explanationRow("判定依据", explanation.basis)
                explanationRow("影响哪些数字", explanation.impact)
                explanationRow("怎么修正", explanation.fix)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(AppTheme.pageBackground)
    }

    private func explanationRow(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .appFont(.caption.weight(.bold))
                .foregroundStyle(.secondary)
            Text(text)
                .appFont(.subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }
}

/// 遛狗页签里共用的格式化
enum WalkFormat {
    /// 47 分钟、1 小时 12 分钟；不足 1 分钟按分钟算
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((max(0, seconds) / 60).rounded())
        if minutes >= 60 {
            let hours = minutes / 60
            let rest = minutes % 60
            return rest == 0 ? "\(hours) 小时" : "\(hours) 小时 \(rest) 分钟"
        }
        return "\(minutes) 分钟"
    }

    /// 分:秒，给移动和停留的明细用
    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded())
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }

    /// 配速（每公里用时），如 15'21"/公里；非正或非有限值给「—」
    static func pace(_ secondsPerKm: Double) -> String {
        guard secondsPerKm.isFinite, secondsPerKm > 0 else { return "—" }
        let total = Int(secondsPerKm.rounded())
        return "\(total / 60)'\(String(format: "%02d", total % 60))\"/公里"
    }

    /// 心率，如 103 次/分；非正或非有限值给「—」
    static func heartRate(_ bpm: Double) -> String {
        guard bpm.isFinite, bpm > 0 else { return "—" }
        return "\(Int(bpm.rounded())) 次/分"
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter
    }()

    static func time(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }
}

// MARK: - 照片标注与放大查看

private struct WalkPhotoAnnotationContext: Identifiable, Equatable {
    let photoID: UUID
    let metadata: WalkPhotoMetadata
    let isNewlyAdded: Bool

    var id: UUID { photoID }
}

private enum WalkPhotoAnnotationChoice: Hashable, Identifiable {
    case photoOnly
    case pee
    case poop(WalkPoopConsistency?)

    var id: String {
        switch self {
        case .photoOnly: return "photoOnly"
        case .pee: return "pee"
        case .poop(let c): return "poop_\(c?.rawValue ?? "unmarked")"
        }
    }

    var title: String {
        switch self {
        case .photoOnly: return "只留照片"
        case .pee: return "💧 尿"
        case .poop(.hard): return "💩 便 · 硬"
        case .poop(.soft): return "💩 便 · 软"
        case .poop(.watery): return "💩 便 · 稀"
        case .poop(nil): return "💩 便（未标）"
        }
    }

    var accentColor: Color {
        switch self {
        case .photoOnly: return .secondary
        case .pee: return AppTheme.brand
        case .poop(.hard): return AppTheme.success
        case .poop(.soft): return AppTheme.warning
        case .poop(.watery): return AppTheme.danger
        case .poop(nil): return AppTheme.warning
        }
    }

    static let allChoices: [WalkPhotoAnnotationChoice] = [
        .photoOnly,
        .pee,
        .poop(.hard),
        .poop(.soft),
        .poop(.watery),
        .poop(nil)
    ]
}

private struct WalkPhotoAnnotationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore
    let session: WalkSession
    let context: WalkPhotoAnnotationContext
    let image: UIImage?

    @State private var selectedChoice: WalkPhotoAnnotationChoice = .photoOnly
    @State private var eventTime: Date = Date()
    @State private var didLoad = false
    @State private var showFullPreview = false

    private var existingEvent: WalkEvent? {
        session.events.first(where: { $0.photoID == context.photoID })
    }

    private var isCapturedInsideWalk: Bool? {
        guard let captured = context.metadata.capturedAt else { return nil }
        let end = session.endedAt ?? Date()
        return captured >= session.startedAt.addingTimeInterval(-300) && captured <= end.addingTimeInterval(300)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 12) {
                        Button {
                            if image != nil { showFullPreview = true }
                        } label: {
                            Group {
                                if let image {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                } else {
                                    Rectangle()
                                        .fill(AppTheme.innerFill)
                                        .overlay {
                                            Image(systemName: "photo")
                                                .foregroundStyle(.tertiary)
                                        }
                                }
                            }
                            .frame(width: 92, height: 92)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(alignment: .bottomTrailing) {
                                if image != nil {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .appFont(.caption2.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(4)
                                        .background(Color.black.opacity(0.55), in: Circle())
                                        .padding(4)
                                }
                            }
                        }
                        .buttonStyle(.plain)

                        VStack(alignment: .leading, spacing: 6) {
                            if let capturedAt = context.metadata.capturedAt {
                                Label("已读取拍摄时间：\(WalkFormat.time(capturedAt))", systemImage: "camera.aperture")
                                    .appFont(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.brand)
                                if isCapturedInsideWalk == false {
                                    Text("这张照片不在本次遛狗时段内，可手动调整。")
                                        .appFont(.caption)
                                        .foregroundStyle(AppTheme.warning)
                                }
                            } else {
                                Label("未读到拍摄时间", systemImage: "clock.badge.questionmark")
                                    .appFont(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text("可在下方手动调整时间。")
                                    .appFont(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if context.metadata.latitude != nil, context.metadata.longitude != nil {
                                Label("含位置信息", systemImage: "mappin.and.ellipse")
                                    .appFont(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("这张照片是什么？")
                            .appFont(.subheadline.weight(.semibold))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
                            ForEach(WalkPhotoAnnotationChoice.allChoices) { choice in
                                let isSelected = selectedChoice == choice
                                Button {
                                    selectedChoice = choice
                                } label: {
                                    Text(choice.title)
                                        .appFont(.caption.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .padding(.horizontal, 8)
                                        .foregroundStyle(isSelected ? .white : Color.primary)
                                        .background(
                                            isSelected ? choice.accentColor : AppTheme.innerFill,
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if selectedChoice != .photoOnly {
                        VStack(alignment: .leading, spacing: 8) {
                            DatePicker("发生时间", selection: $eventTime, displayedComponents: [.date, .hourAndMinute])
                                .appFont(.subheadline)
                        }
                        .padding(12)
                        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
                    }
                }
                .padding()
            }
            .background(AppTheme.pageBackground)
            .navigationTitle(context.isNewlyAdded ? "标注新照片" : "标注照片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(context.isNewlyAdded ? "跳过" : "取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        saveAnnotation()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                if !didLoad {
                    didLoad = true
                    if let existing = existingEvent {
                        eventTime = existing.timestamp
                        switch existing.kind {
                        case .pee:
                            selectedChoice = .pee
                        case .poop:
                            selectedChoice = .poop(existing.consistency)
                        }
                    } else {
                        eventTime = context.metadata.capturedAt ?? session.startedAt
                        selectedChoice = .photoOnly
                    }
                }
            }
            .fullScreenCover(isPresented: $showFullPreview) {
                if let image {
                    WalkSingleZoomViewer(image: image)
                }
            }
        }
    }

    private func saveAnnotation() {
        var events = store.walkSession(id: session.id)?.events ?? session.events
        events.removeAll { $0.photoID == context.photoID }
        switch selectedChoice {
        case .photoOnly:
            break
        case .pee:
            events.append(
                WalkEvent(
                    kind: .pee,
                    timestamp: eventTime,
                    latitude: context.metadata.latitude,
                    longitude: context.metadata.longitude,
                    photoID: context.photoID
                )
            )
        case .poop(let consistency):
            events.append(
                WalkEvent(
                    kind: .poop,
                    timestamp: eventTime,
                    latitude: context.metadata.latitude,
                    longitude: context.metadata.longitude,
                    consistency: consistency,
                    photoID: context.photoID
                )
            )
        }
        events.sort { $0.timestamp < $1.timestamp }
        store.saveWalkEvents(events, for: session.id)
    }
}

private struct WalkPhotoViewerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let photoIDs: [UUID]
    let photoImages: [UUID: UIImage]
    let photoMetadata: [UUID: WalkPhotoMetadata]
    let events: [WalkEvent]
    let onAnnotate: (UUID) -> Void

    @State private var currentPhotoID: UUID
    @State private var dismissDragOffset: CGFloat = 0

    init(
        photoIDs: [UUID],
        initialPhotoID: UUID,
        photoImages: [UUID: UIImage],
        photoMetadata: [UUID: WalkPhotoMetadata],
        events: [WalkEvent],
        onAnnotate: @escaping (UUID) -> Void
    ) {
        self.photoIDs = photoIDs
        self.photoImages = photoImages
        self.photoMetadata = photoMetadata
        self.events = events
        self.onAnnotate = onAnnotate
        _currentPhotoID = State(initialValue: initialPhotoID)
    }

    private var currentEvent: WalkEvent? {
        events.first(where: { $0.photoID == currentPhotoID })
    }

    private var currentCapturedAt: Date? {
        photoMetadata[currentPhotoID]?.capturedAt
    }

    private var backgroundOpacity: Double {
        let progress = min(abs(dismissDragOffset) / 360.0, 1.0)
        return max(0.25, 1.0 - progress * 0.75)
    }

    var body: some View {
        TabView(selection: $currentPhotoID) {
            ForEach(photoIDs, id: \.self) { id in
                Group {
                    if let image = photoImages[id] {
                        ZoomablePhotoView(
                            image: image,
                            onDismiss: { dismiss() },
                            onDismissDragChanged: { dismissDragOffset = $0 }
                        )
                    } else {
                        ProgressView()
                            .tint(.white)
                    }
                }
                .tag(id)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: photoIDs.count > 1 ? .automatic : .never))
        .background {
            Color.black
                .opacity(backgroundOpacity)
                .ignoresSafeArea()
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Color.black.opacity(0.6), in: Circle())
                        .contentShape(Circle())
                }
                Spacer()
                if let index = photoIDs.firstIndex(of: currentPhotoID), photoIDs.count > 1 {
                    Text("\(index + 1) / \(photoIDs.count)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.6), in: Capsule())
                }
                Spacer()
                Button {
                    onAnnotate(currentPhotoID)
                } label: {
                    Label(currentEvent == nil ? "标注" : "改标注", systemImage: "tag")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(AppTheme.brand.opacity(0.95), in: Capsule())
                        .contentShape(Capsule())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .opacity(max(0, 1.0 - abs(dismissDragOffset) / 140.0))
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 10) {
                if let event = currentEvent {
                    HStack(spacing: 4) {
                        Text(event.kind.emoji)
                        Text(event.kind.label)
                            .fontWeight(.semibold)
                        if let consistency = event.consistency {
                            Text("· \(consistency.label)")
                                .fontWeight(.semibold)
                        }
                        Text(WalkFormat.time(event.timestamp))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .font(.caption)
                    .foregroundStyle(.white)
                } else if let capturedAt = currentCapturedAt {
                    Label("拍摄于 \(WalkFormat.time(capturedAt)) · 未标注", systemImage: "camera")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.9))
                } else {
                    Text("未标注")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.6), in: Capsule())
            .padding(.bottom, 12)
            .opacity(max(0, 1.0 - abs(dismissDragOffset) / 140.0))
        }
    }
}

private struct WalkSingleZoomViewer: View {
    @Environment(\.dismiss) private var dismiss
    let image: UIImage
    @State private var dismissDragOffset: CGFloat = 0

    private var backgroundOpacity: Double {
        let progress = min(abs(dismissDragOffset) / 360.0, 1.0)
        return max(0.25, 1.0 - progress * 0.75)
    }

    var body: some View {
        ZoomablePhotoView(
            image: image,
            onDismiss: { dismiss() },
            onDismissDragChanged: { dismissDragOffset = $0 }
        )
        .background {
            Color.black
                .opacity(backgroundOpacity)
                .ignoresSafeArea()
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Color.black.opacity(0.6), in: Circle())
                        .contentShape(Circle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .opacity(max(0, 1.0 - abs(dismissDragOffset) / 140.0))
        }
    }
}

/// 支持双指缩放、双击放大/还原、放大后拖动查看、未放大时上下拖动关闭遮罩
private struct ZoomablePhotoView: View {
    let image: UIImage
    var onDismiss: (() -> Void)? = nil
    var onDismissDragChanged: ((CGFloat) -> Void)? = nil

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var verticalDismissOffset: CGFloat = 0
    @State private var isDismissDragging = false

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .scaleEffect(scale)
            .offset(x: offset.width, y: offset.height + verticalDismissOffset)
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        let updated = lastScale * value
                        scale = min(max(updated, 1), 5)
                    }
                    .onEnded { _ in
                        if scale <= 1.01 {
                            withAnimation(.spring(duration: 0.25)) {
                                scale = 1
                                lastScale = 1
                                offset = .zero
                                lastOffset = .zero
                            }
                        } else {
                            lastScale = scale
                        }
                    }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        if scale > 1.01 {
                            offset = CGSize(
                                width: lastOffset.width + value.translation.width,
                                height: lastOffset.height + value.translation.height
                            )
                        } else if onDismiss != nil {
                            let dx = abs(value.translation.width)
                            let dy = abs(value.translation.height)
                            if isDismissDragging || (dy > dx * 1.15 && dy > 10) {
                                isDismissDragging = true
                                verticalDismissOffset = value.translation.height
                                onDismissDragChanged?(verticalDismissOffset)
                            }
                        }
                    }
                    .onEnded { value in
                        if scale > 1.01 {
                            lastOffset = offset
                        } else if isDismissDragging {
                            isDismissDragging = false
                            let shouldDismiss = abs(verticalDismissOffset) > 110 || abs(value.predictedEndTranslation.height) > 220
                            if shouldDismiss {
                                onDismissDragChanged?(0)
                                onDismiss?()
                            } else {
                                withAnimation(.spring(duration: 0.25)) {
                                    verticalDismissOffset = 0
                                }
                                onDismissDragChanged?(0)
                            }
                        }
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(.spring(duration: 0.25)) {
                    if scale > 1.01 {
                        scale = 1
                        lastScale = 1
                        offset = .zero
                        lastOffset = .zero
                    } else {
                        scale = 2.5
                        lastScale = 2.5
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
    }
}
