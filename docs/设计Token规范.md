# 设计 Token 与视觉规范

> 落地文件：`Sources/AppTheme.swift`（App 与 MemoWidget 共用，已在 `project.yml` 的 MemoWidget sources 里登记）、`Sources/AppChrome.swift`（统一页头 / 搜索框）、`Sources/AppFont.swift`（可缩放字体）。
> 首屏样板：`Sources/PetFeedingView.swift`（宠物进食主页）与 `Sources/PetWeightCard.swift`。
> 2026-12-17 UI 2.0（方案 A）起：底部改系统原生 `TabView`，`tabBarClearance` 由 84pt 降为 16pt（系统自动下发安全区）；语义色、表面色改为深浅自适应；第 4–10 节中历史「84pt / 大标题」描述仅代表当时改版，实际均走 `.appTabBarBottomInset()` 与 `AppPageHeader`。
> 2026-12-25 UI 3.0（素纸手记 · Paper & Ink）：见 §12。
> 2026-12-28 UI 4.0（清屿宠记 · Cool Pet Journal）：第 1–3 节 Token 已切换为 4.0 统一冰川蓝冷调体系（晨雾清蓝 / 极夜星蓝、彻底去紫调、定制萌宠手绘头像、去红框重复脉冲条、去顶部四层套娃、精简今日餐单统一由 Hero 主入口录入、修复全角 `＋` 缺字方块）；交互设计稿见 `.zcode/design/ui-4.0-cozy-pet-journal.html`，整体改版说明见 §13。

## 1. 语义色 Token

| Token | 浅色 / 深色 | 用途 |
|---|---|---|
| `AppTheme.brand` | `#2563A6` / `#5FA4E8` 冰川钴蓝 | 全站统一主色：主按钮、选中态、当前进度环/活跃指示 |
| `AppTheme.terracotta` | `#248299` / `#57BED4` 峡湾冰青 | 进食缺口提示、脂肪图例、副渐变辅色（沿用原属性名保持兼容） |
| `AppTheme.success` | `#258A74` / `#55C2A9` 极地松绿 | 达标、完成勾选、正常状态、已同步 |
| `AppTheme.warning` | `#B88230` / `#E5B25D` 冷雾琥珀 | 超热量 / 超时 / 需确认 / 旧营养数据提示 |
| `AppTheme.danger` | `#C94D59` / `#EA7782` 冷绯红 | 删除、停止记录、录音中、高危异常 |
| `AppTheme.medical` | `#3B6D8C` / `#76AED0` 深海钢蓝 | 医疗 / 用药 / 病史标识、蛋白图例（同色系去紫） |
| `AppTheme.walkTeal` | `#237E8A` / `#57BFC9` 冰湖青蓝 | 遛狗户外 / 低速段 / 标本徽标 |
| `AppTheme.deviceBadge` | `#6B7B90` / `#8EA0B6` 冷石板灰 | 手表 / 手机 / 补录等来源徽标，与琥珀警示区分 |
| `AppTheme.neutralData` | `#94A3B8` / `#73849B` 冷雾灰 | 未达标 / 中性数据（状态圆点、趋势柱） |
| `AppTheme.dogAvatarTint` / `catAvatarTint` | `#DCEBFA`/`#243A54` · `#D9EFF2`/`#1E3B42` | 宠物头像柔冷底色（天青 / 冰青） |

色底统一用 `AppTheme.soft(color, opacity:)`（默认 13%）。语义色经 `adaptiveColor(light:dark:)` 按 `UIColor` trait 自动切换深浅色。UI 已清除裸写的 `Color.red / .green / .orange / Color.accentColor` 与 `.tertiarySystemFill`，统一改走语义色与表面 Token。

## 2. 表面、圆角与间距

| Token | 值 | 说明 |
|---|---|---|
| `pageBackground` / `cardBackground` / `innerFill` | `#F2F5F9`→`#FFFFFF`→`#E8EEF5`（浅：冰雾蓝白 / 纯白浮层 / 浅雾蓝灰）/ `#0F141C`→`#171E29`→`#202938`（深：深海夜蓝 / 深板岩蓝 / 深蓝内嵌） | 三层冷调表面：页面画布 / 卡片浮层 / 内嵌填充 |
| `cardBorder` / `dashedLine` / `trackFill` | 深蓝 7.5% / 10% / 8.5%（浅），冰雾白 8.5% / 11% / 11%（深） | 卡片 0.65pt 细描边、手帐虚线分隔与进度底轨 |
| `cardShadow` | 浅：深蓝 5%；深：黑 42% | 卡片微冷投影（半径 10 / y 3） |
| `widgetScrim` / `widgetInnerFill` | 浅 `#F5F8FC` 78% / 深蓝 6%；深 `#141C27` 80% / 冰雾白 8% | 透明小组件冰雾磨砂护目底与内嵌薄纱 |
| `cardRadius` | 18pt | 大卡片：Hero 卡、主功能卡、餐次/汇总大卡 |
| `innerRadius` | 13pt | 内嵌块 / 子卡 / 提示条 |
| 胶囊 / 徽标 / 按钮 | `Capsule()` | 不再混用 14 / 12 / 11 / 10 多套圆角（10pt 仅保留给小控件） |
| `cardPadding` / `innerPadding` / `sectionSpacing` | 14 / 11 / 12 | 卡片内边距 / 内嵌内边距 / 区块间距 |
| `tabBarClearance` | 16pt | 滚动内容底部呼吸留白（`.appTabBarBottomInset()`）；底部安全区由系统原生 TabView 自动下发 |

## 3. 控件

- `.appCard(padding:heroWash:leftStripe:)`：大卡片容器（18pt 连续圆角 + 14pt 内边距 + 象牙/胡桃纸底 + 0.6pt 细描边 + 微暖投影；`heroWash` 在顶部叠一层 6.8% 语义色光晕，用于各页 Hero 卡；`leftStripe` 在左侧叠 3.5pt 手帐印记色条，用于分组/记录/纪要卡）。
- `.appInnerCard(padding:fill:)`：内嵌块容器（13pt 连续圆角 + 11pt 内边距 + 亚麻底）。
- `AppDashedDivider`：手帐虚线分隔（4-3 虚线、0.9pt），替代生硬 `Divider()`。
- `.appFormSurface()`：Form / List 统一暖纸表面（隐藏系统滚动底 + `pageBackground` 画布），配合每个 `Section` 的 `.listRowBackground(AppTheme.cardBackground)` 组成「象牙分组卡」；所有 sheet 表单、设置页与二级列表页均已接入。
- `AppBadge(text:color:font:)`：胶囊徽标（语义色 13% 底 + 语义色文字）。
- 三层级胶囊按钮（全站唯一标准）：`AppPrimaryPillButtonStyle(tint:compact:)` 实心渐变主按钮（白字 + 同色柔影，高 42/32）/ `AppSecondaryPillButtonStyle(tint:compact:)` 语义色浅底次按钮（12% 底 + 26% 描边）/ `AppGhostPillButtonStyle(compact:)` 亚麻底幽灵按钮；`AppTintedCapsuleButtonStyle(tint:)` 保留给行内小胶囊。禁用态统一 45% 透明度（`@Environment(\.isEnabled)`）；`compact: true` 对应原 `.controlSize(.small)` 的 32pt 行内按钮。历史页面的系统 `.buttonStyle(.bordered / .borderedProminent)` 已全部迁移，不再新增。
- `AppPageHeader`（`Sources/AppChrome.swift`）：全站统一紧凑玻璃页头 = 25pt 衬线粗体标题（`design(.serif)`）+ 可选状态胶囊 `AppHeaderStatusPill` + 右侧玻璃工具胶囊（`AppHeaderIcon` 页内工具 + `AppHeaderToolDivider` + ⚙️ 设置按钮，`appGlassCapsule()` 在 iOS 26+ 用 `.glassEffect`，旧系统降级 `.ultraThinMaterial`）。⚙️ 通过环境值 `\.openAppSettings` 唤起设置 sheet，`\.hasSettingsAlert` 控制红点。
- `AppSearchBar(text:placeholder:)`：36pt 胶囊搜索框（病史 & 语音备忘共用）。
- 文字统一用 `.appFont(...)`（`Sources/AppFont.swift`），按根视图注入的 `\.appFontScale`（`FontSizeStore.scale`，默认 1.0）缩放；`AppFont.design(_:)` 可在缩放字体上指定 `.serif`，用于 Hero 数字与标题的 Serif + Sans 混排。
- 每块区域最多 1 个主按钮（填充）+ 1 个次按钮（轻描边/浅底），其余动作收进 `⋯` 菜单。

## 4. 宠物进食主页重设计

节奏：顶部上下文（宠物切换 + 日期条 + 轻量旧数据提醒）→ 热量 Hero 卡 → 晚间缺口建议 → 早/午/晚餐与加餐 → 身体与趋势（体重卡 + 近 7 天热量趋势）。

- **Hero 卡**：左侧 86pt 主进度环（品牌蓝，表示当前进度）+「已摄入 / 目标 kcal」大字 + 状态文案（达标绿 / 超限琥珀 / 未达标弱化为次要文字）；下方总重、蛋白、脂肪、碳水胶囊（小色点区分）；底部「+ 记一笔」主按钮 +「拍照识食」次按钮 + `⋯` 菜单（复制昨日记录 / 从相册选图识食 / 打开识食面板）。
- **晚间智能补给**：仅 17 点后且当天有缺口时出现；缺口明显给 1–2 条建议 +「+ 记入餐次」；接近目标收成单行轻提示条。
- **餐次卡**：餐次名 + 小计胶囊 + 右侧唯一录入胶囊 `MealQuickAddPill`（`＋ 记一笔`，品牌蓝 12% 浅底 + 1pt 26% 描边 + 加号图标，高 28；空态只留「暂无X记录」灰字，加餐空态同款胶囊 `＋ 记加餐`）；记录行把食物名、热量、克重放在第一视觉层，营养拆解与备注降为第二行次要信息。
- **身体与趋势**：体重卡（有效体重 + 趋势 + 记体重，次按钮为浅底胶囊）+ 近 7 天柱状图（达标绿 / 超限琥珀 / 未达标中性灰，点柱联动日期）。

## 5. 今日待办主页重设计

落地文件：`Sources/TodayView.swift`。节奏：顶部 Hero 卡（上层状态摘要 → 下层快捷筛选 + 实时活动）→ 视图控制条 → 分组/清单卡片 → 空态。

- **状态色口径**：无待办 / 全部完成 = `success` 柔和薄荷绿；存在未完成 = `brand` 钴蓝（进度环 + 主操作）；逾期 / 超时 / 实时活动未启用 = `warning` 暖琥珀；挂起失败 / 读取失败 = `danger` 珊瑚红。不再混用系统 `.orange` / `.red`。
- **无待办 vs 已清空**：无待办 = 空进度环 + 薄荷绿 ✓ + 中性灰「无待办」胶囊 +「今天暂无待办」；已清空 = 满薄荷绿环 + ✓ + 薄荷绿「已清空」胶囊 + 薄荷绿「今日待办已全部清空」。
- **Hero 卡分层**：上层 = 52pt 进度环 + 公历/农历 + 完成比或状态胶囊 + 状态文案（未完成时的超时项用琥珀浅底胶囊）；细分割线；下层 = 分类筛选胶囊条 + 锁屏实时活动条（14pt 内嵌圆角块）。
- **实时活动条**：未挂起时单行突出主胶囊「挂锁屏」；已挂起时薄荷绿点 +「锁屏已挂起 · 分类名」+「刷新」（钴蓝浅底胶囊）+「关闭」（灰浅底胶囊）+ 分类选择菜单；系统未启用 / 挂起失败改用独立浅底轻提示条（图标 + 文案），不挤压主条。
- **统一胶囊**：`TodayChip`（可选圆点 + 文案 + 尾部计数/✓；选中 = 语义色 16% 底 + 1pt 语义色描边）复用于 Hero 分类筛选与新建弹窗分类选择；主/次胶囊按钮 `TodayPrimaryPillButtonStyle` / `TodaySecondaryPillButtonStyle`。
- **视图控制条**：左分段「分组 / 清单」与右「已完成 N」胶囊统一高 34pt；「已完成 N」在隐藏态用钴蓝文字提示可展开。已完成项默认折叠（`todayShowCompleted = false`），展开后淡出显示（透明度 0.78）。
- **待办行**：未完成 = 22pt 分类色空心圆 + 标题 15.5pt medium + 右侧逾期（琥珀浅底胶囊）/ 时间标签；备注、重复、分类徽标降为标题下辅助小字行；已完成 = 薄荷绿打勾 + 删除线置灰，不显示辅助信息。
- **分组卡头部**：4×18 分类色条 + 分类名 + 状态胶囊（「剩 N」分类色 / 「已清空」薄荷绿带 ✓）+ `plus.circle.fill` 快捷新建。
- **清单模式**：逾期优先（含全天逾期）→ 有具体时间按时间升序 → 无时间；「今日日程」与「已完成」各自独立成卡。
- **弹窗 QuickCreateReminderSheet**：保持「内容 → 所属分类 → 时间与重复」三段；分类胶囊复用 `TodayChip`；「设定具体时间」默认关闭，开启后才展开 DatePicker（带过渡动画）。
- **动效**：勾选保留轻触觉反馈；行切换用 0.2s easeInOut + 透明度过渡，避免整块卡片大幅跳动。

## 6. 遛狗主页重设计

落地文件：`Sources/WalkHomeView.swift`（统计页 `Sources/WalkStatsView.swift` 同步对齐卡片与间距）。节奏：轻量页头 → 狗狗切换条 → 日期条 → 动态状态区（按优先级浮现）→ 日常浏览区（提示 → 能量结余 → 当日记录 → 动作行）。

- **顶部节奏**：隐藏系统导航栏（`.toolbar(.hidden, for: .navigationBar)`），页头左侧 28pt 粗体「遛狗」+ 当前状态胶囊（6pt 圆点 + 文案，语义色 12% 底：钴蓝 = 等定位，珊瑚红 = 记录中，琥珀 = 未正常结束 / 待确认，薄荷绿 = 已自动导入 / 当天已遛，中性灰 = 没遛 / 无记录）；右上 36pt 圆形图标按钮 `chart.bar`（统计）与 `ellipsis`（设置手表 / 标记没遛 / 同时遛了另一只狗）。切宠条选中态 = 钴蓝 16% 底 + 1.2pt 描边，正在记录的那只带珊瑚红小圆点；非今天「回今天」用 `AppTintedCapsuleButtonStyle` 钴蓝浅底胶囊。
- **动态状态有序浮现**：顺序为「手机定位进行中 → 未正常结束恢复 → 手表候选确认 → 自动导入提示」，条件区块用 `.transition(.asymmetric(insertion: .opacity + .move(edge: .top), removal: .opacity))`，由 `dynamicStateKey`（跟踪状态 / 未结束会话 / 候选列表 / 提示条 / 权限被拒）驱动 `.animation(.snappy(duration: 0.28))`；日期与切宠不触发动画。
- **进行中面板（最高优先级）**：珊瑚红状态圆点 + 标题（正在等定位… / 正在用手机记录遛狗）+ 开始时刻；三列指标（实时距离 / 时长 mm:ss 用 `TimelineView` 每秒刷新 / 速度 m/s + 配速）用竖分割线分隔；150pt 路线预览（14pt 圆角灰底，无点显示占位）；通栏珊瑚红胶囊「结束记录」（`WalkActionButtonStyle(prominent: true, tint: danger)`）。
- **恢复横幅**：琥珀 12% 底 + 警示图标圆底 +「上次遛狗没有正常结束」+「HH:mm 开始 · 还没有结束时间」；操作行右对齐：珊瑚红浅底「删除」+ 琥珀填充主胶囊「补结束」，减少多余说明。
- **候选确认卡**：标题行 `applewatch` 琥珀图标 + 数量；每条候选独立 14pt 内嵌块（`AppTheme.innerFill`）：首行时间 · 时长 + 右侧绑定狗胶囊（未绑定琥珀「未选狗」）；次行原因 + 冷灰 `AppBadge`「来自「来源名」」；按钮行主胶囊（导入 / 用手表这条 / 补录距离）+ 未绑定「选狗」菜单 + 右侧珊瑚红浅底「忽略」。
- **自动导入提示**：薄荷绿 10% 底 14pt 圆角轻横幅（图标 + 文案 + 薄荷绿浅底「撤销」胶囊 + `×`），不再用大卡。
- **定位权限引导**：琥珀 12% 底 + 图标圆底 + 精简标题 + 小字；琥珀填充「去设置」+ 浅灰「改用手动补录」。
- **能量结余卡**：标题「能量结余」+ 副行「近 14 天 · 摄入与消耗的差值」+ `AppBadge`（已校准薄荷绿 / 系数 x.xx · 数据不足中性灰）；130pt 柱图口径不变（正结余薄荷绿 75% / 负结余琥珀 75% / 无效日灰柱 / 7 天均线钴蓝 / 0 虚线）；主文案精简为「近 7 天累计 ±N kcal」（正绿负琥珀 title3 粗体）≈ ±x kg + 实际体重 + 方向一致/不一致徽标；维持摄入与免责口径降级为 caption2 secondary / tertiary。
- **当日记录卡**：标题 + 条数胶囊 + 中性灰「已标记没遛」徽标；记录行 = 44pt 缩略图 + 时间 + 冷灰来源 `AppBadge` + 珊瑚红「进行中」+ 副行「时长 · 距离」（距离加粗主色）+ 强度小格 +「≈ N kcal」；空态带小图标。
- **动作行**：通栏胶囊主/次按钮（`WalkActionButtonStyle`）；今天且无手表记录且无候选时「开始遛狗」为品牌蓝填充主按钮，否则两者均为浅灰底次按钮；底部说明小字保留。
- **统计页对齐**：`WalkStatsView` 所有卡片改用 `.appCard()`，卡片间距 `AppTheme.sectionSpacing`（14），滚动内容 `.appTabBarBottomInset()` 预留 84pt；记录行来源徽标改用 `AppBadge`。

## 7. 宠物病史主页与二级页重设计

落地文件：`Sources/PetMedicalView.swift`（主页）、`Sources/LabTrendDashboardView.swift`（指标趋势看板 + 单指标详情）、`Sources/ReportScannerSheet.swift`（扫描录入报告）、`Sources/MedicalDetailViews.swift`（检测报告详情 + 参考范围条）。节奏：切宠条 → 健康摘要卡（状态与风险 → 核心指标 → 操作入口）→ 搜索与筛选 → 病历时间线 → 空态卡。

- **健康摘要卡分层**：`.appCard()` 内用两条细分割线拉开三层，层内不再堆无边框文字。
  - ① 状态与风险：档案行（物种 emoji + 名字 + 物种/性别/年龄/体重 + 品种）+ 右侧「健康标签」（钴蓝浅底胶囊）与「档案」（中性浅底胶囊）；过敏（珊瑚红）/ 慢性病（琥珀）风险胶囊，未记录时给一条「未记录过敏史 / 慢性病，点此补充」浅灰胶囊；下方 14pt 内嵌块「此刻需要关注」——正在用药（紫药丸图标块 + 药名列表 + `用药中` 徽标）与最多 3 条即将到期的疫苗/驱虫/复诊（7 天内琥珀标出「N 项临近」+「待写入提醒」/「已同步提醒」，其余中性色）。
  - ② 核心指标：「我的关注指标」标题行 + 钴蓝浅底「管理 / ＋ 添加关注」胶囊；横向指标卡（指标短名 + 标本 + 状态徽标 / title3 数值 + 单位 / 迷你折线 `MedicalSparkline` / 日期 · 变化量），异常卡用状态色浅底 + 描边；空态为 14pt 浅灰内嵌条「添加本宠常驻关注指标（如 TT4、CREA、ALT 等）」（关注按宠物独立，不跨宠共享）。「近期异常关注指标」独立成块（珊瑚红 6% 底 14pt 圆角，白底胶囊芯片：指标短名 + 标本 + 数值 + ↑↓），只取**该宠物已关注指标中最新一次异常**的项（按指标 × 标本去重，最多 6 项）；未关注任何指标时不显示该块，点芯片进报告详情，点关注指标卡进单指标趋势或报告详情。
  - ③ 操作入口：唯一主按钮「扫描 / 导入报告」（钴蓝填充胶囊，高 46，`MedicalPrimaryPillButtonStyle`）；次操作行统一高 36 浅灰胶囊 `MedicalActionPillLabel`：「记病历 / 驱虫」菜单、「指标趋势」按钮、`⋯` 图标胶囊菜单（生成 PDF 病历摘要 / 编辑健康标签 / 编辑宠物档案）。
- **搜索与筛选**：搜索框与筛选胶囊统一为 `Capsule()`、同高 36（`medicalSearchControlHeight`）；筛选选中态 = 钴蓝 16% 底 + 1.2pt 钴蓝描边，未选 = 卡片底 + 1pt 细分隔描边。
- **病历时间线卡片**：`.appCard()`，卡片间距 14。头部 = 类型徽标（事件类型色 14% 底）+ 日期 / 标题 headline / 医院 · 医生 caption（`building.2` 图标）；右上为 30pt 圆形浅灰图标按钮（添加报告 / 编辑）。摘要行「症状 / 诊断 / 处置」= 34pt 固定宽标签胶囊 + subheadline 正文，最多 2 行。用药块 = 紫 8% 底 14pt 内嵌块（24pt 药丸图标块 + 药名 + 用法摘要 + `用药中` / `已停药` 徽标）；疫苗/驱虫条与复诊条共用 `visitInfoStrip`（26pt 语义图标块 + 文案 + 右侧「写入提醒」语义浅底胶囊 /「已提醒·列表名」），统一 14pt 圆角与左右对齐。症状图片缩略图 78pt / 12pt 圆角；药盒原图入口为 32pt 浅灰胶囊。关联报告行 = 类别图标块 32pt + 标题 + 摘要预览 + 右侧「异常」（珊瑚红）/「正常」（薄荷绿）`AppBadge` + chevron，异常行带珊瑚红 6% 底与 22% 描边；点进报告详情看参考范围条（`IndicatorRangeBar` 新增 低 / 正常 / 高 刻度）。
- **空态卡**：所有筛选/搜索共用同一结构：60pt 语义浅底圆图标 + 标题 + 说明 + 动作区；用药/驱虫空态 = 主胶囊「拍照扫药盒」+ 次菜单「其他录入方式」（扫驱虫/疫苗盒、手动记用药、手动记疫苗/驱虫），其余筛选 = 主胶囊「立即扫描检测/影像报告」，异常筛选与搜索无动作。
- **指标趋势看板**：筛选区搜索框改 36pt 胶囊，标本胶囊与主页筛选同款描边样式；趋势概览卡（`.appCard()`）= 指标名 + 标本 + 右上关注星（overlay 34pt 点击区）；主视觉为「最新值（title2 粗体，异常用状态色）+ 单位 + 状态徽标」+ 变化量（钴蓝）+「共 N 次 · 最近日期」；右侧 92×44 迷你折线 `LabMiniSparkline`（折线 + 淡色面积 + 末点圆点，异常跟状态色）。单指标详情头卡 = 34pt 最新值 + 单位 + 右上状态徽标 + 右侧「较上次」变化量 + 参考范围 + 完整折线图；历次检测明细独立 `.appCard()`，底部保留 84pt 安全区。
- **扫描录入报告**：Form 顶部三步进度条「① 采集 → ② 核对表头与指标 → ③ 保存」（已采集内容后第 1 步打勾、第 2 步高亮）；「① 采集报告」三个 66pt 圆角方块（拍照扫描为钴蓝填充主块，相册多选 / 导入 PDF 为钴蓝 10% 浅底）；其余分区标题统一带「② 核对：」前缀（归属宠物与就诊归并 / 报告表头信息 / 检验指标 / 检查印象、所见与临床提示 / 补充备注）；表单底部与导航栏同款「③ 保存」胶囊主按钮（`保存报告` / `合并保存`，不可保存时置灰）。
- **二级页底部安全区**：`MedicalReportDetailView` 与 `LabTrendSeriesDetailView` 为压栈二级页，滚动内容保留 `.appTabBarBottomInset()` 84pt；`LabTrendDashboardView` 与 `ReportScannerSheet` 为 sheet 呈现，无需预留。

## 8. 设置页重设计

落地文件：`Sources/SettingsView.swift` + `Sources/SettingsComponents.swift`。目标：从「系统设置清单」收敛为「分组清晰 + 状态一眼可见但不抢戏」。

- **分组顺序**：条件异常提示（不占分组标题）→ 完整备份 · 全量 → 单模块导出 · 报告 → 通用与小组件 → 遛狗与定位 → 模型与云端。
- **数据与备份两层**：第一层「完整备份 · 全量」= 全量导出 / 全量导入（ZIP）；第二层「单模块导出 · 报告」= 喂食备份、病史备份、喂食报告 PDF。同类入口不再平铺堆砌。
- **统一组件**：`SettingsIconTile`（28pt 连续圆角方块 + 语义色 14% 浅底 + 14pt 图标）、`SettingsStatusText`（caption 等宽数字 + 单行尾部截断 + 最小缩放 0.85）、`SettingsRow`（图标框 + 标题 + 可选副标题 + 右侧状态 + 箭头，统一最小行高 44）。状态列：手表绑定名 / 未绑定，手机定位诊断（有错误时琥珀色），云端模型「已就绪 / 未配置」。
- **异常提示**：`SettingsNoticeCard`（12pt 内嵌圆角卡）：图标 + 标题 + 逐条说明 + 可选浅底胶囊动作（「知道了」）。保存失败用 `danger`，文件损坏留档用 `warning`；放在列表顶部、无分组标题、不抢主入口视觉。
- **弹窗三段式**：`SheetStepHeader(step:title:subtitle:)`（序号圆标 + 标题 + 副标题）统一「① 选范围/选项 → ② 进度或预览 → ③ 结果反馈/保存」；`SheetResultBanner`（薄荷绿/珊瑚红 10% 浅底块）统一结果反馈；`.sheetCardRow()` 让结果卡去掉系统行底色；各设置弹窗 Form / List 底部 `.contentMargins(.bottom, 24, for: .scrollContent)` 留白。

## 9. 小组件与灵动岛重设计

落地文件：`WidgetSources/WidgetTheme.swift`（小组件 / 实时活动共用，复用 `AppTheme` 语义色）、`MemoWidgetViews.swift`、`MemoLiveActivity.swift`、`PetFeedingWidgetView.swift`、`Sources/TodoRowView.swift`。

- **语义色映射**：小组件不再各自写 hex，统一走 `WidgetTheme.brand / success / warning / danger / neutral`；待办逾期标改 `AppTheme.warning` 浅底胶囊，默认圆圈改 `AppTheme.brand`。
- **进度指示**：`WidgetProgressRing`（进度环：品牌蓝表示当前进度，中心放百分比 / 剩余数）与 `WidgetProgressBar`（4–6pt 胶囊条）统一所有尺寸；待办已清空时强调色切 `success`；进食进度环固定 `brand`，状态文字达标绿 / 超限琥珀 / 未达标次要色（同主 App Hero 卡）。
- **透明 / Liquid Glass 可读性**：透明外观下容器在壁纸切片之上叠 `systemBackground` 62% 底色（`WidgetTheme.containerFill(isTransparent: true)`），内嵌块与底轨改用 `primary` 低透明度；浅色模式压白、深色模式压黑，壁纸杂乱时数字与勾选态仍清晰。
- **今日待办小组件**：小号 = 头部 + 最多 4 行 + 底部胶囊进度条与完成比；中号三栏 = 每栏 14pt 内嵌卡 + `WidgetCountBadge` 计数胶囊（清空显示 ✓）；中号单分类 = 左侧 52pt 进度环 + 右侧列表；大号 / 超大 = 头部计数胶囊 + 顶部进度条 + 列表；锁屏矩形 = 分类圆点 + 剩余数 + 3pt 进度条 + 2 行待办。
- **实时活动 / 灵动岛**：锁屏卡片 = 状态图标 +「今日待办 · 分类名」+ 状态胶囊（N 待办 / 已清空）+ 圆形刷新按钮 + 胶囊进度条 + 待办行 + 汇总行；灵动岛展开 = 分类名 + 状态胶囊 + 最多 3 行待办（超出只显示「还有 N 项」）；紧凑态单分类显示 17pt 进度环 + 图标，多分类显示余量圆点；最小态只留剩余数 / ✓。
- **宠物进食小组件**：小号 = 宠物名 + 状态徽标 + 44pt 进度环 +「已摄入 / 目标」+ 状态文案 + 建议内嵌块（圆形加号快捷记一笔）；中号 = 左侧 104pt 内嵌卡（名称 / 52pt 环 / 数值 / 状态）+ 右侧分餐明细 + 缺口建议胶囊；大号 = 头部宠物名 + 体重胶囊 + 热量 + 百分比徽标 → 6pt 进度条与状态 / 宏量行 → 缺口建议块（差 N kcal 浅底徽标）→ 今日进食明细（热量为主、克重为辅，行距 8pt + 垂直 2pt 留白）；锁屏矩形 = 名称 + 数值 + 4pt 进度条 + 单行缺口或状态。

## 10. 语音备忘重设计

落地文件：`Sources/VoiceMemoView.swift`（主页）、`Sources/VoiceMemoDetailView.swift`（纪要详情）、`Sources/VoiceMemoRecorderSheet.swift`（拾音台）、`Sources/VoiceMemoSettingsSheet.swift`（设置弹窗）。目标：录音/处理状态高辨识但不喧宾夺主，列表与详情三标签更有呼吸感。

- **状态分层**：录音/暂停统一用珊瑚红 `danger` 作为高强状态色（暂停时圆点转琥珀 `warning`）；主页顶部横幅与主控卡主按钮同步变色，其余元素保持次要色。
- **录音中横幅**：精简为「状态 + 已录 mm:ss · 重点 N 处 + 展开」两行，珊瑚红 9% 底 + 22% 描边 20pt 卡；按钮文字不再写长句；进出用顶部滑入 + 淡出过渡。
- **主控卡**：引擎状态收成一行 6pt 状态点 + 次要色 caption2 短文案，右侧预设胶囊（滑块 + 预设短标签）进设置；主按钮为通栏大胶囊（约 62pt，左 38pt 圆底图标 + 标题/副标题 + 右侧 chevron），空闲钴蓝、录音/暂停珊瑚红并带同色柔影；筛选胶囊选中 = 钴蓝 12% 底 + 36% 描边，未选 = 内嵌灰底，计数等宽数字。
- **纪要卡（先抓重点）**：`.appCard(padding: 16)`，标题 headline 2 行 + 元信息（日期 · 时长 · 说话人数 · 导入）；状态徽标走 `AppBadge` 轻量胶囊（整理中钴蓝 / 待处理琥珀 / 弱声 +N 琥珀）；预览块内嵌 14pt：处理中只显示阶段 + 百分比 + 钴蓝进度条（钴蓝 7% 底），完成后整块收口换成「要点 N + 待办 N」+ 首条要点（subheadline medium，2 行）+ 首条未完成待办或次条要点（caption 次要色，1 行）；仅待办时显示前 2 条；说话人胶囊统一 6pt 间距、9/4 内边距、6pt 色点。
- **详情头卡与播放器**：标题 + 重命名、日期 · 时长 · 引擎徽标；播放器收进 14pt 内嵌卡：44pt 钴蓝圆形播放/暂停 + 进度条 + 当前/总时长 + 钴蓝浅底胶囊倍速 + 通栏分段音轨（弱声增强 / 原始录音）；说话人标签一行（色点 + 可选星标 + 名字 + 铅笔，点按编辑）。
- **提示按需呈现**：处理中进度卡；离线/失败琥珀浅底卡；引擎升级提示默认收成单行（图标 + 标题 +「查看 / 收起」+ 关闭），展开才显示说明、下载进度与「下载并重转 / 引擎设置」；纠错建议薄荷绿浅底卡；按钮统一胶囊主/次样式（`VoiceMemoPrimaryCapsuleStyle` / `VoiceMemoSoftCapsuleStyle`）。
- **三标签统一**：标签名固定「要点与待办 / 全文转文字 / 时间轴」；外卡统一 `.appCard(padding: 16)`、内嵌行 12 内边距 / 14pt 圆角、卡片间距 `AppTheme.sectionSpacing`（14）；滚动底部 `.appTabBarBottomInset()` 预留 84pt，toast 抬到 `tabBarClearance + 12`。
  - 要点与待办：关键词 `#词` 钴蓝 10% 胶囊；要点卡 = N 条中性徽标 + 钴蓝浅底「重提重点」胶囊 + 要点行（类别徽标 / 说话人 / 星标 / 钴蓝浅底时间胶囊）；待办卡 = 剩 N / 已清徽标 + 钴蓝浅底「添加」胶囊 + 32pt 勾选热区 + 负责/节点/试听小字行 + 28pt 删除。
  - 全文转文字：控制卡（标题 + 共 N 字徽标 + 阅读视图分段 + 操作胶囊行 + 12pt 圆角搜索框）；高亮句 = 语义色 8% 底 + 3pt 左色条 + 类别/★胶囊 + 试听时间，普通句 4pt 水平内边距、lineSpacing 5；搜索无结果给空提示；长按菜单含纠错。
  - 时间轴：对话气泡卡 20pt 圆角 + 16 内边距（与另两标签外卡一致），当前播放句薄荷绿描边 + 5% 浅底；头部标星 28pt 热区 + 试听胶囊；底部「原始 dBFS · 置信度」+ 冷灰浅底「编辑」胶囊 + 钴蓝浅底「高敏重转」胶囊；长按菜单含标星 / 试听 / 编辑换人 / 纠正错词 / 高敏重转 / 复制。
- **拾音台**：计时 Hero 卡 = 状态胶囊 + 薄荷绿「熄屏 / 切微信不断录」徽标 + 58pt 圆角等宽大计时 + 输入名 / 已标 N 处重点 + 重点时间点星标胶囊行；监听卡（双电平条 + 拾音模式 / 灵敏度分段）；实时草稿卡；底部常驻控制条统一 48pt 高胶囊（标重点琥珀浅底 / 暂停继续冷灰浅底 / 结束整理珊瑚红填充）。
- **设置弹窗**：Form 按「核心引擎 / 模型 → 拾音与识别 → 词典与热词 → 系统与权限」四组；Toggle 与 Picker 统一 `.tint(brand)`；云端共用配置卡内嵌 14pt 圆角 + 状态胶囊；热词表与错词替换合并进「词典与热词」分组，各自带小标题与空态说明。


## 11. UI 2.0 整体改版（方案 A · 2026-12-17）

设计稿：`.zcode/design/overall-ui-redesign.html`（方案 A · 5 页签舒展栏 + 顶栏「设置」）。落地文件：`Sources/MouseMemoApp.swift`、`Sources/AppChrome.swift`、`Sources/AppTheme.swift`、`Sources/SettingsView.swift` 与 5 个页签根视图。

- **底部导航**：改回系统原生 `TabView`，只保留 5 个高频页签，标签 2 字：待办 / 进食 / 遛狗 / 病史 / 语音；iOS 26+ 自动呈 Liquid Glass 悬浮胶囊并自动下发底部安全区，删除自绘 `AppTabBar` 与键盘隐藏逻辑。
- **设置**：不再占页签；`SettingsView` 增加 `showsDoneButton`，作为 sheet 从各页签顶栏 ⚙️ 弹出（内嵌 `NavigationStack`，inline 标题 + 右上「完成」），`openAppSettings` / `hasSettingsAlert` 环境值统一驱动。
- **统一页头**：5 个页签根页全部隐藏系统导航栏，改用 `AppPageHeader`：
  - 今日待办：标题 + 完成比/状态胶囊；工具 `+`、`⋯`（刷新 / 打开系统提醒事项）+ ⚙️。
  - 宠物进食：标题 + 达标区间/百分比胶囊；工具 汇总、宠物列表、进食项目 + ⚙️。
  - 遛狗：标题 + 状态胶囊；工具 统计、更多菜单 + ⚙️。
  - 宠物病史：标题 + 「N 诊 · M 单」医疗紫胶囊（无记录「暂无记录」）；工具 扫报告、`+` 菜单 + ⚙️。
  - 语音备忘：标题 + 引擎状态胶囊（离线就绪 / 混合引擎就绪 / 引擎未就绪）；工具 导入外部音频（`.fileImporter`，UTType.audio）、语音设置 + ⚙️；`.searchable` 改为页头下方 `AppSearchBar`。
- **空态统一**：无宠物空态页头仍保留（设置可达），按钮改 `AppPrimaryPillButtonStyle` / `AppSecondaryPillButtonStyle`。
- **Hero 卡**：今日待办、宠物进食、遛狗、宠物病史、语音备忘主卡统一 `.appCard(heroWash:)` 顶部语义光晕；遛狗结束记录按钮改 `AppPrimaryPillButtonStyle(tint: coralRed)`。
- **字体大小**：设置页新增「通用与小组件 → 字体大小」，全部文字经 `AppFont` / `.appFont()` 全局缩放（见 `docs/UI现状说明.md` §7）。

## 12. UI 3.0 整体改版（素纸手记 · Paper & Ink · 2026-12-25）

设计稿：`.zcode/design/ui-3.0-warm-editorial.html`（含浅色「暖纸」/ 深色「深夜书房」、5 主页、3 个二级页、3 个统一弹窗、透明小组件与灵动岛、字号 100%/115% 预览）。落地：`AppTheme` / `AppFont` / `AppChrome`、5 个页签根视图、`PetSwitcher`、全部 Form/List 弹窗、`WidgetTheme` 与各小组件视图。

- **视觉气质**：去钴蓝冷白，改「奶油宣纸 `#F6F2EA` + 松烟墨 + 鼠尾草墨绿 `#3D6B58` 主色 + 陶土暖橘 `#C86D44` 点缀」；深色升级为「深夜书房」暖炭黑胡桃（`#13110F` → `#1D1916` → `#26211D`）；保留系统原生 iOS 26 Liquid Glass 悬浮标签栏与页头玻璃工具胶囊。
- **手帐排版**：`AppPageHeader` 标题改 25pt 衬线粗体；Hero 大数字、进度环中心百分比、体重/指标最新值、语音时长统一 `design(.serif)` + `.monospacedDigit()`；分组/记录/纪要卡用 `.appCard(leftStripe:)` 左边线印记色条与 `AppDashedDivider` 虚线分隔替代硬 `Divider()`。
- **首屏瘦身**：
  - 宠物进食：早/午/晚/加餐 4 张独立餐次卡合并为一张「今日餐单手帐卡」，空餐次自动收折为单行快捷入口；Hero 环 86→74pt、状态改 `AppBadge`、底部说明并入环侧。
  - 宠物病史：健康摘要卡精简为两层封面卡（档案与风险 + 临近提醒 → 统一「关注指标」横滑条，异常指标自动置顶并带朱砂红左竖线）；操作栏收成单行。
  - 语音备忘：纪要卡用左边线区分处理中 / 弱声 / 普通；主控卡录音中 `heroWash` 切朱砂红。
- **跨页签脉冲联动**：`GlobalPetSwitcherStrip` 传入 `currentTab` 后变为「切宠卡 + 虚线 + 今日状态脉冲条」（🥣 进食 %/待记食 · 🐾 今日距离/记录中/休息/未遛 · 🩺 用药与异常数/就诊报告数），当前页签胶囊为静态高亮，其余胶囊点按经 `\.switchAppTab` 直接切换页签；进食/遛狗/病史三页共用。
- **弹窗与二级页统一**：新增 `AppFormSurfaceModifier`（`.appFormSurface()` = 隐藏系统滚动底 + `pageBackground` 宣纸/胡桃画布），全部 30 个 `Form` / `List` 容器（含设置、备份、导出/导入、病史编辑、用药、提醒、语音各编辑 sheet、报告扫描、指标校对、PDF 导出）均叠加 `.listRowBackground(AppTheme.cardBackground)` 象牙分组卡；`SlicePickerView` 等 ScrollView 弹窗同步暖纸底。
- **设置页**：List 分组保持象牙底 + 虚线分组；图标块、状态文字沿用 `SettingsComponents`，`rowButton` 右侧状态走语义色（已就绪青苔绿 / 未配置次要色）。
- **小组件与实时活动**：`WidgetTheme` 常规外观改奶油宣纸/胡桃纸底（`AppTheme.cardBackground`）、内嵌块 `AppTheme.innerFill`、底轨 `AppTheme.trackFill`；透明外观叠暖纸磨砂护目底 `AppTheme.widgetScrim`（浅色 `#FCF9F2` 78% / 深色 `#1C1815` 80%）与内嵌薄纱 `AppTheme.widgetInnerFill`（6% / 8%）；待办/进食/遛狗小组件进度环中心与主数字改衬线等宽；`WalkWidgetView` 主数字 `rounded → serif`。
- **杂项收敛**：全部 `Color(uiColor: .tertiarySystemFill)` 迁移到 `AppTheme.innerFill` / `AppTheme.trackFill`；裸写 `Color.red / .green / .orange / Color.accentColor` 迁移到 `AppTheme.danger / success / warning / brand`；模型层分类色 hex 与用户数据保持不变。

## 13. UI 4.0 整体改版（清屿宠记 · Cool Pet Journal · 2026-12-28）

设计稿：`.zcode/design/ui-4.0-cozy-pet-journal.html`（含 5 主页交互预览、浅/深色切换与 UI 3.0/4.0 同屏对比）。落地：`Resources/Assets.xcassets/PetAvatarDog.imageset` & `PetAvatarCat.imageset`、`Sources/AppTheme.swift`、`Sources/AppChrome.swift`、`Sources/PetSwitcher.swift`、`Sources/PetFeedingView.swift`、`Sources/PetWeightCard.swift`、`Sources/WalkHomeView.swift`、`Sources/PetMedicalView.swift`、`Sources/PetProfileViews.swift`、`Sources/MouseMemoApp.swift`、`WidgetSources/WidgetTheme.swift`、`WidgetSources/PetFeedingWidgetView.swift`。

- **统一冰川蓝冷调体系（彻底去紫调）**：浅色「晨雾清蓝」（`#F2F5F9` 画布 / `#FFFFFF` 纯白浮层 / `#E8EEF5` 浅雾内嵌），深色「极夜星蓝」（`#0F141C` / `#171E29` / `#202938`）；5 个页签主操作与 Hero 渐变统一冰川钴蓝 `#2563A6` / `#5FA4E8` 与峡湾冰青 `#248299` / `#57BED4`，病史标识收拢为深海钢蓝 `#3B6D8C` / `#76AED0`，PDF 导出同步去紫。
- **定制手绘萌宠头像（`PetAvatarView`）**：在 `Assets.xcassets` 内置 512×512 Q 版白博美（`PetAvatarDog`）与蓝金渐层（`PetAvatarCat`）手绘头像，App 与桌面小组件共享；切宠胶囊、宠物三页 Hero 头卡、宠物列表弹窗与进食小组件全面接入。
- **去红框双层页签 + 去顶部四层套娃**：保留底部 5 个高频页签，彻底删除 `GlobalPetSwitcherStrip` 内与底栏重复的脉冲跳转条和外层白卡外壳；切宠条瘦身为浮在画布上的单行头像胶囊（进食页在头像外圈绘制 2pt 细腻进度环，选中态隐藏重复 `%`，让百分比唯一聚焦在 Hero 主环）；进食 / 遛狗日期切换改用无边框 32pt `AppInlineDateBar`；旧营养数据提示收为轻量单行提示条。
- **顶栏减负 + 精简餐单统一入口**：进食页顶栏由 4 图标收束为「进食汇总 + `⋯` 更多菜单（宠物列表/设定进食项目/数据重算/备份）+ ⚙️ 设置」；「今日餐单」移除空餐次占位行和每行重复的「记午餐/记晚餐/记加餐」与分餐「记一笔」按钮，只展示已记餐次，所有新增统一由 Hero 主按钮「+ 记一笔 / 拍照识食」完成。
- **遛狗页猫咪友好态 + 真机豆腐块修复**：切到猫咪进入「遛狗」页时展示「猫咪居家日」安心提示卡；全站排查并清除所有全角 `＋`（`PetFeedingView` / `PetWeightCard` / `PetMedicalView`），统一改为原生 SF Symbol `plus`，彻底消除 iOS 26 缺字方块 `▯`。
