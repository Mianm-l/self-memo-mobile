# self-memo-mobile(随手备忘)

只装在自己 iPhone 上的原生工具 App。底部 5 个页签:**今日待办**、**宠物进食**、**遛狗**、**宠物病史**、**语音备忘**(系统原生 TabView,2 字短标签);**设置**收在各页签顶栏右上角 ⚙️ 弹窗进入。另带桌面小组件、锁屏小组件和锁屏实时活动。

数据全部存在本机。默认不联网,只有在设置里主动配置并启用大模型接口后,才会把照片或音频发给所配的云端服务。

| 项 | 内容 |
|---|---|
| 技术栈 | Swift + SwiftUI;WidgetKit、ActivityKit、AppIntents、EventKit、Vision、Speech、CoreLocation、HealthKit |
| 工程 | XcodeGen(`project.yml`),生成的 `MouseMemo.xcodeproj` 不入库。共三个 target:主 App `MouseMemo`、小组件扩展 `MemoWidget`、单元测试 `MouseMemoTests` |
| 三方依赖 | 只有 `sherpa-onnx`(SPM,端侧语音识别)。模型在 App 里按需下载,不占安装包 |
| 最低系统 | iOS 17.0(可配置小组件依赖 iOS 17 的 AppIntents) |
| 数据 | 进食、病史、语音备忘、遛狗都存本机(App 共享容器里的 JSON + 路线/附件/音频文件),可在设置页全量导出/导入;待办来自系统提醒事项,App 不落盘 |
| 发布 | 在 `testflight` 分支开发;推 `testflight-*` tag,由 GitHub Actions 签名并上传 TestFlight |

---

## 功能

### 今日待办(第 1 页签 + 小组件)

待办读自系统「提醒事项」(EventKit),App 自己不存。没给权限时,小组件会显示授权提示。

- **范围**
  - 待办:未完成、且截止日期是今天的提醒(往日逾期的不算)。
  - 已完成:今天完成的提醒;没有完成时间的按截止日算。
- **行样式**
  - 待办:分类色空心圆,带到期时间;逾期的用暖琥珀标出。
  - 已完成:薄荷绿底打勾,删除线置灰;默认折叠在视图条右侧的「已完成 N」胶囊里,可展开查看。
- **点击切换完成**:App、桌面小组件、锁屏矩形小组件和实时活动卡片都能点,改动实时写回提醒事项,各处同步刷新。
- **桌面中号小组件有两种排法**
  - 选「全部」:三栏同屏,最多展示 3 个分类。
  - 选单个分类:左边进度环,右边宽栏列表。
- **实时活动与灵动岛**
  - 纯本地 ActivityKit(`pushType: nil`):不需要推送权限,免费 Apple ID 侧载也能用。
  - 头部用小圆点显示各分类还剩几条,一次最多展示 4 条待办,右上角可手动刷新。
  - 系统限制实时活动最长 8 小时。App 内置了「挂起 / 刷新 / 关闭锁屏待办」快捷指令动作,可以配合自动化定时续期。
- **小组件**
  - 每 30 分钟申请一次刷新,实际频率由 iOS 调度。点非按钮的空白处跳到系统「提醒事项」。
  - 长按小组件 → 编辑 → 选分类。每个分类都可以单独加一个小组件,不选则显示全部。
- **全局搜索与统一时间线**(页头放大镜)
  - 搜索框为空时按天汇总所有模块:今日待办、进食、体重、遛狗、病史(就诊与独立报告)、语音备忘;默认近 30 天,底部可加载更早的 30 天。
  - 输入关键词跨模块搜索:空白分词、多词 AND、标题命中优先;可按类型筛选,多宠时可只看当前宠物(待办与语音不绑宠物,始终保留)。
  - 点结果跳转:语音直接打开纪要详情;进食/体重/遛狗/病史切到对应页签并定位到该宠物与日期。
  - 纯逻辑在 `Sources/GlobalSearchIndex.swift`,时间线/搜索单测见 `GlobalSearchIndexTests`。

### 宠物进食(第 2 页签)

- **档案与记录**
  - 多宠物档案。
  - 进食项目库:食物可以按比例换算,也可以是单一原料。
  - 按天 × 餐次记录进食。
- **识别**
  - 拍照识食:估算克重和热量。
  - 识别食品营养标签:默认用本地文字识别,也可以改用云端视觉模型。
- **分析**
  - 体重记录与趋势。
  - 营养数据更新后,可以按新数据重算历史记录。
  - 缺口喂食建议。
  - 导出进食报告 PDF。
- **小组件**:展示当日进度,支持快捷记一笔。

> 多宠时,进食 / 遛狗 / 病史三页顶部共用同一条全局宠物切换条(`Sources/PetSwitcher.swift`),选中结果写回 `selectedPetID` 并同步小组件「跟随 App」;遛狗记录进行中切换查看会先弹确认,不会停止记录;sheet 内的宠物选择保持独立。

### 宠物病史(第 4 页签)

- 就诊记录:体检、用药、疫苗驱虫等,附检测报告。
- 报告可以拍照或导入 PDF。用本地文字识别解析化验指标,再逐项校对。
- 化验指标趋势看板。
- 药品包装识别。
- 导出病史报告 PDF。

### 遛狗(第 3 页签)

三种来源一视同仁:

- **Apple Watch 自动导入(主)**:给狗戴的表录「户外步行」,回家连上手机后 App 从 Apple 健康读训练和路线
  (HealthKit 只读,只申请「体能训练」「锻炼路线」「心率」和「步行跑步距离」),满足条件的自动导入并可撤销;和手机或补录记录
  时间重叠达 60% 自动合并,不满足条件的进候选行等人点。**手表导入依赖 TestFlight 包**——AltStore 免费签名
  带不上 HealthKit entitlement,读健康必报错(装在 testflight 分支发的包没有这个问题)。
  导入时同时读训练期间的平均 / 最高心率(25–250 次/分之外当无效值);平均配速按有效距离和时长算,
  分段配速用训练关联的「步行跑步距离」样本切段(1 公里以内每 250 米、1–3 公里每 500 米、3 公里以上每公里,
  最后一段为余下距离;用时按样本时间戳插值、含停留,和平均配速同口径;每段平均心率取该段时段内的心率样本);
  没同步到路线的训练也照样展示距离、时长、配速、分段和心率。
  旧版本导入、还没心率或分段配速的记录,回到前台刷新时自动回填。
- **手机定位(次)**:点「开始遛狗」记录,只申请「使用期间」权限,后台持续定位靠 `location` 后台模式;
  20 分钟无位移自动结束,每 30 秒存检查点崩溃可恢复;合格定位始终没有确认到位移(一直原地或定位未更新)时
  不保存 0 米空记录,删除占位会话并转手动补录(时长已填好);进行中面板显示定位精度,位置连续 45 秒几乎不动
  提示「位置未更新」。设置页「遛狗定位诊断」开关可把原始定位样本写进临时文件并导出,用于排查读不到数据。
- **手动补录(兜底)**。

定位样本经聚合器算成距离、停留、速度分区(停留/嗅闻/散步/小跑/冲刺)和抽稀路线,车速段(>21 km/h)不计距离
但留在时长里,路线画虚线。**强度口径按宠物档案调整**(`Sources/WalkIntensityProfile.swift`):以成年中型犬
0.75 / 1.5 / 3.5 m/s 为基准,按体重分体型档(超小 ×0.75、小 ×0.85、中 ×1.0、大 ×1.15、超大 ×1.25)、
年龄阶段(幼年/老年 ×0.85,老年门槛小型 10 岁、中型 8 岁、大型 7 岁)、短鼻品种关键词(×0.85)和物种
(猫 ×0.65)相乘(限 0.55–1.3);直方图数据不变,中高强度、速度分区、路线着色和导出都按这只宠物的阈值现算,
阈值落在 0.25 m/s 格内按线性比例折算,改档案或补年龄后历史记录自动重算。按天看记录与逐分钟速度曲线,统计页看日/周/月、轨迹重叠单图;「没遛」标记区分
没记录和确实没遛;和这只狗自己的基线比,给出活动下降、强度下降、活动和进食同减等非诊断性提示;
能量结余卡以 MER 为锚估算,带个体校准;用药上下文只并列陈述近期开始/停用的药。
设置页可绑定手表(哪块表、戴在哪只狗身上)、测试读取、管理忽略过的训练。

- **小组件**:`WalkWidget`(桌面小/中号 + 锁屏圆形/矩形/内联),展示今天是否已遛、距离、时长、中高强度分钟数,并与近 7 天日均对比画进度环;进行中显示「记录中」,没遛标记显示「休息」。
  - 配置可固定某只宠物,留空跟随 App 当前选中宠物;背景样式与透明定位沿用进食小组件的选项。
  - 数据来自 `Sources/WalkWidgetSnapshot.swift`(纯逻辑,主 App 与小组件共用),`PetFeedingStore.save()` 时同时刷新 `PetFeedingWidget` 与 `WalkWidget`;记录中的实时进度仍由 `WalkLiveActivity` 负责。

### 语音备忘(第 5 页签)

默认纯本地离线,也可以选择复用云端模型。

- **拾音与增强**:为手持、近中距离的对话场景调过。
  - 用 `.measurement` 模式拾音,不设门限。
  - `Accelerate/vDSP` 做两遍高通去掉手握噪声,在 2.4 kHz 附近提亮辅音。
  - 分段独立做响度均衡(2.5 秒局部滑窗 + 18 秒分片归一化),多人对话时大声的人不会把小声的压下去。
- **转写引擎**
  - `sherpa-onnx` 端侧 `SenseVoiceSmall`(int8):在 App 内按需下载,适合长录音连续识别。
  - iOS 26+ 的 `SpeechTranscriber`。
  - 苹果分段识别:解决停顿处截断、吞字的问题。
- **云端(默认关闭)**:可以一键共用「宠物进食」已配置的模型 API Key 和端点,用来做云端转写、错词精校和纪要提炼。
- **整理**
  - 全文转文字页:重点句高亮、一键标星、全文搜索和编辑。
  - 纠错:拼音同音热词,以及「错词 → 正词」自动纠偏。
  - 说话人:用 MFCC 和基频 F0 聚类区分说话人,支持改名和合并。
  - 双轨回放:原声和弱声增强版两条音轨。
  - 提取要点和行动项。
- **导入与分享**:可以导入外部音频,结果可以复制为 Markdown 分享。
- **多格式导出**(详情页「更多 → 导出…」,`Sources/VoiceMemoExport.swift` / `VoiceExportSheet.swift`):
  - Markdown 纪要(可勾选要点/行动项/全文/对话/说话人/时间戳/弱声标注/仅星标句)、纯文本纪要、带时间戳逐字稿、SRT 字幕(可导入剪映/播放器)、按说话人分段 Markdown、JSON 结构化(完整字段,只导出不导入)。
  - 实时预览、复制、按格式命名分享文件;默认 Markdown 输出与原实现逐字节一致,单测见 `VoiceMemoExportTests`。

### 设置(各页签顶栏右上角 ⚙️ 弹窗)

- 入口:5 个页签统一使用紧凑玻璃页头 `AppPageHeader`(26pt 标题 + 状态胶囊 + 页内工具 + ⚙️),点 ⚙️ 以 sheet 打开设置,右上角「完成」关闭。

- **全量导出 / 导入**:在「设置 → 数据与备份」里。
  - 导出:把进食、病史、语音 3 个模块打成一个 `.zip`,按模块分目录。
    - 就诊、检验、喂食、体重另附 CSV,方便用 Excel 分析。
    - 语音附上每条的转写 Markdown 和原始音频。
    - 包里还有 `manifest.json` 和 `导出说明.md`。
    - 音频和病史附件可以分别不导出,以控制体积。
  - 导入:从同一入口选 `.zip`,恢复三类数据,附件和音频一并落盘。可以全量覆盖,也可以按 ID 合并。
  - 全量覆盖时,被移出的附件和音频会先留快照,保留 7 天。如果备份包里没带附件或音频,确认弹窗会写明将移出多少。
  - 系统「提醒事项」由 iCloud 自己同步,App 只读,不进备份。
- **单独备份**:喂食和病史可以各自单独备份。
- 导出进食报告 PDF。
- 小组件透明背景。
- **字体大小**:「设置 → 通用与小组件 → 字体大小」,参考微信样式:上方气泡实时预览,下方滑块按 `FontSizeConfig` 动态生成刻度并标注具体 pt(默认 12pt–24pt,标准 17pt),也可自定义区间内任意 pt;完成后全局生效并持久化到 UserDefaults,取消不保存。设置页自身也随字号缩放(`SettingsView` 自行注入 `appFontScale` 并观察 `FontSizeStore`,分组标题 / 脚注 / 完成按钮都走 `appFont`),调完返回立即生效。
- 云端模型设置,见下一节。
- 数据文件损坏而被留档,或者保存失败时,提示也显示在这一页顶部。

---

## 云端模型

识图(拍照识食、营养标签)和语音(转写、精校、纪要)共用一份配置。API Key 存在 Keychain 里,其余设置存本机。没启用就不会发起任何请求。

除 Claude 外,预设都走 OpenAI Chat Completions 兼容协议(`/chat/completions`):

| 预设 | 默认 Base URL | 默认模型 |
|---|---|---|
| 阿里千问(百炼) | `https://dashscope.aliyuncs.com/compatible-mode/v1` | `qwen-vl-max-latest` |
| OpenAI | `https://api.openai.com/v1` | `gpt-4o-mini` |
| 智谱 GLM-4V | `https://open.bigmodel.cn/api/paas/v4` | `glm-4v-flash` |
| DeepSeek | `https://api.deepseek.com/v1` | `deepseek-chat` |
| Claude(Anthropic) | `https://api.anthropic.com/v1` | `claude-opus-5-5` |
| 自定义兼容接口 | 自填 | 自填 |

Claude 走 Anthropic 原生 Messages API(`Sources/ClaudeMessagesClient.swift`):
- 请求发到 `/messages`,用 `x-api-key` 鉴权。系统提示放在顶层 `system` 字段,图片用 base64 image 块。
- 不发 `temperature`:所用的 API 版本 `anthropic-version: 2026-10-21` 遇到这个参数会直接返回 400。
- Base URL 是 `api.anthropic.com` 时,开启服务端拒答回退(`fallbacks: "default"`)。
- Claude 不支持音频输入,所以语音的云端转写不走 Claude,只用它做精校和纪要。

设置页可以测试连接,也可以从 `/models` 拉取可选的模型列表。新增预设改 `Sources/FoodVisionSettings.swift` 里的 `FoodVisionProviderPreset`;语音这边怎么复用这份配置,在 `Sources/VoiceCloudTranscriber.swift` 的 `resolveEndpoint` 里。

---

## 开发

### 本地构建与测试(macOS)

```sh
brew install xcodegen
xcodegen generate                      # 生成 MouseMemo.xcodeproj
open MouseMemo.xcodeproj

# 命令行跑单元测试(模拟器 ID 换成本机的,可用 xcrun simctl list devices available 查)
xcodebuild test -project MouseMemo.xcodeproj -scheme MouseMemo \
  -destination 'platform=iOS Simulator,id=<UDID>' \
  -derivedDataPath "$PWD/build/dd"
```

`-derivedDataPath` 要用项目里的绝对路径(`build/` 已被 gitignore)。放到 `/tmp` 下时,onnxruntime xcframework 的符号链接会因为 `/tmp` 和 `/private/tmp` 不一致而报路径越界。

### 约定

- **`Sources/` 按文件名前缀分模块**,对照下面的目录结构。
- **两个 target 共用的文件**:在 `project.yml` 的 `MemoWidget.sources` 里逐个列出,包括 `RemindersStore`、`PetFeedingStore`、`PetWeightModels`、`DataFileRecovery` 等。改这些文件时,要保证小组件 target 也能编译。
- **改口径**:比如「当天」的定义、行数上限、刷新间隔,在 `RemindersStore`、`MemoListWidget`、`MemoLiveActivityManager` 里调。
- **单元测试**:放在 `Tests/MouseMemoTests/`,覆盖纯逻辑:体重判定、缺口建议、备份解码、营养标签数字解析。
  - 仓库是公开的,样例一律用虚构数据。
  - 改判定规则或备份字段时,同步补用例。
- **测试版**:用 `project.yml` 里的 `Test` 构建配置。
  - 标识:bundle ID `com.weizhesoft.mousememo.test`,App Group `group.com.weizhesoft.mousememo.test`,URL scheme `mousememo-test`。
  - entitlements 在根目录的 `MouseMemo-Test.entitlements` 和 `MemoWidget-Test.entitlements`。
  - App Group 和 scheme 由构建变量 `MOUSEMEMO_APP_GROUP` / `MOUSEMEMO_URL_SCHEME` 写进 Info.plist,代码再从 Info.plist 读(见 `TransparentBackgroundStore`)。
  - 要改测试版的标识,构建变量和 entitlements 两处一起改。
- **分支**:日常开发直接在 `testflight` 分支上做。`main` 原停在切换 bundle ID 之前的旧版本(`com.mouse.memo.*`),界面重设计与关注指标修复已合入 `testflight`(2026-12-16);后续 `main` 的新改动继续按需合入,冲突时以 `testflight` 的 bundle ID / 签名口径为准。

### 目录结构

```
self-memo-mobile/
├── project.yml                        # XcodeGen:主 App、MemoWidget 扩展(含两个 target 共用的文件清单)、单元测试;Test 配置是测试版
├── MouseMemo-Test.entitlements / MemoWidget-Test.entitlements   # 测试版的 App Group(与正式版隔离)
├── Sources/                           # 主 App,按文件名前缀分模块
│   ├── MouseMemoApp.swift             # 入口:5 个页签系统原生 TabView、设置 sheet 唤起与外部文件/URL 分发
│   ├── AppChrome.swift                # 全站统一紧凑玻璃页头 AppPageHeader(25pt 衬线标题+状态胶囊+工具胶囊+⚙️)、AppSearchBar 与设置/跨页签环境值
│   ├── AppTheme.swift                 # 全局 Design Token 3.0「素纸手记」(自适应语义色/奶油宣纸与深夜书房表面/圆角/间距)与 appCard(leftStripe)、AppDashedDivider、appFormSurface、AppBadge、三层级胶囊按钮(两个 target 共用)
│   ├── AppFont.swift                  # 可缩放字体 AppFont 与 .appFont() 修饰器,按全局倍率解析字号(两个 target 共用,小组件默认 1.0)
│   ├── FontSizeSettings / FontSizeSettingsView   # 字体大小配置(区间/标准值/动态刻度)、持久化 Store 与微信样式预览 + 滑块页
│   ├── TodayView / Memo* / RemindersStore / TodoRowView / ToggleLiveActivityIntent   # 今日待办、实时活动、快捷指令
│   ├── PetFeeding* / Feeding* / Food* / NutritionLabelOCR / PetWeight*   # 宠物进食:档案、记录、识图、体重、建议、报告 PDF
│   ├── PetMedical* / Medical* / LabTrend* / ReportScanner* / MedicineBoxOCR   # 宠物病史:病历、报告扫描识别、趋势、PDF
│   ├── Walk* / HealthWorkoutImporter  # 遛狗:手表导入、手机定位、聚合器、分析器、页签界面、阶段 0 验证页
│   ├── Voice*                         # 语音备忘:录音、增强、端侧/云端转写、说话人、纪要
│   ├── FoodVisionSettings* / ClaudeMessagesClient   # 云端模型配置(识图与语音共用)与 Claude Messages API
│   ├── GlobalDataExport / GlobalDataImport / SettingsView / SettingsComponents   # 全量导出导入,设置页(统一图标框/状态行/异常卡/三段式弹窗组件)
│   ├── TransparentBackgroundStore / SlicePickerView           # 小组件透明背景
│   └── DataFileRecovery.swift         # 数据文件保护:损坏留档、保存失败记录、导入快照(两个 target 共用)
├── WidgetSources/                     # 小组件扩展
│   ├── MemoWidgets.swift              # 入口
│   ├── WidgetTheme.swift              # 小组件共用 Token:进度环、进度条、徽标、透明背景下的可读底色
│   ├── MemoListWidget / MemoWidgetViews / ReminderEntities / ToggleReminderIntent   # 待办小组件、选分类、勾选
│   ├── MemoLiveActivity.swift         # 实时活动与灵动岛
│   └── PetFeedingWidget* / FeedingWidgetIntents   # 进食小组件与快捷记录
├── Tests/MouseMemoTests/              # 单元测试,在 iPhone 模拟器上的 App 里运行
├── tools/walk-harness/                # 遛狗聚合器的 Node 测试台与验收用例(不编进 App)
├── Resources/Assets.xcassets/         # 图标:正式版 AppIcon,测试版 AppIcon-Test
└── .github/workflows/
    ├── testflight.yml                 # 签名并上传 TestFlight:推 testflight-* tag 触发
    ├── build.yml                      # 免签名 ipa:任意分支 push 都触发,非 main 分支另出测试版 ipa
    └── test.yml                       # 单元测试:任意分支 push 都触发,与出包互不影响
```

---

## 发布流程(TestFlight)

```
testflight 分支 push → Actions 自动跑编译 + 单元测试
                     → 打 testflight-* tag 并推送 → 签名上传 TestFlight → 手机上的 TestFlight App 安装
```

1. **开发**:改动直接提交到 `testflight` 分支并 push。`build.yml` 和 `test.yml` 会自动跑编译和单元测试;只改 `*.md` 的提交不会触发。
2. **上传**:确认构建和测试都通过后,打 tag 推送:
   ```sh
   git tag testflight-$(date +%Y%m%d-%H%M) && git push origin --tags
   ```
   `testflight.yml` 会正式签名打包,然后直接上传 App Store Connect。
   - 构建号 = 1000 + 这个工作流的运行序号,每次自动递增,不用改 `project.yml`。
   - 版本号沿用 `project.yml` 里的 `MARKETING_VERSION`。发新版本时手动改它,主 App 和小组件两处一起改。
   - 签名用云端管理的分发证书,不需要在 CI 上放证书和描述文件。
3. **安装**:App Store Connect 处理大约 10 到 30 分钟,之后内部测试员就能在 TestFlight App 里安装或更新。Info.plist 已声明 `ITSAppUsesNonExemptEncryption: false`,不会再问出口合规问题。给外部测试员要先过 Beta 审核。

### 所需配置

| 项 | 内容 |
|---|---|
| Apple 团队 | `TGDH5H52UA`(付费开发者账号) |
| App Store Connect | 已建好 bundle ID 为 `com.weizhesoft.mousememo` 的 App;小组件是 `com.weizhesoft.mousememo.widget` |
| 仓库 Secrets | `ASC_KEY_ID`、`ASC_ISSUER_ID`、`ASC_KEY_P8`(.p8 私钥全文) |
| API Key 角色 | 必须是 **Admin**。权限不够时,导出那一步会报 `Cloud signing permission error` |

换 Key 时重新设置 Secrets,在本机终端运行:

```sh
gh secret set ASC_KEY_ID --body '<Key ID>'
gh secret set ASC_KEY_P8 < <.p8 文件路径>
```

推送 `.github/workflows/` 下的文件,需要 gh 令牌带 `workflow` 权限:`gh auth refresh -h github.com -s workflow`。

`workflow_dispatch` 只对默认分支 `main` 上的工作流生效,所以 `testflight.yml` 在 Actions 页没有手动运行按钮,只能推 tag 触发。

## 备用:免签名 ipa + AltStore 侧载

`build.yml` 每次 push 都会出 `MouseMemo-unsigned-ipa`,非 main 分支还会多出一个测试版 `MouseMemo-test-unsigned-ipa`,在那次运行页面底部下载。

- **测试版**:用 `project.yml` 的 `Test` 构建配置打包,是独立的 App。
  - 名字带「测试」,图标有「测试版」色带。
  - bundle ID 和 App Group 都和正式版不同,两者可以装在同一台手机上,数据互不相通。
  - 构建号取运行序号,可以直接覆盖安装上一版测试版。

在 Windows 上用 AltStore 侧载:

1. **装驱动**:电脑要有 Apple 设备驱动。这里装的是官网版 iTunes(在 D 盘)。新版 iTunes 不含 Bonjour,要用 Wi-Fi 发现设备得另装 Bonjour;走 USB 不受影响。
2. **装 AltServer**:装在 `D:\Program Files\AltServer`,开机自启(用 Startup 快捷方式)。
   - 它的 MSI 不认 `INSTALLDIR`,所以是先装到默认位置,再移到 D 盘,然后用 `mklink /J` 链回原路径。
3. **从手机侧载**:Windows 版 AltServer 的托盘菜单没有「Sideload .ipa」(那是 macOS 版才有的),得在手机上操作:
   1. 把 ipa 传到手机「文件」里(用微信文件传输助手即可)。
   2. 打开手机上的 AltStore → My Apps → `+` → 选 ipa。
   3. 输入 Apple ID。开了双重认证的账号,用 App 专用密码。

   全程要用 USB 连着电脑,或者在同一 Wi-Fi 下,并且 AltServer 在运行。
4. **首次安装**:
   - 信任开发者:设置 → 通用 → VPN与设备管理 → Apple ID → 信任。
   - 开启开发者模式:设置 → 隐私与安全性 → 开发者模式,重启后 60 秒内点「启用」。
5. **更新**:bundle ID 相同,直接侧载新 ipa 覆盖安装。数据在 App 共享容器里,覆盖安装不丢。

### 免费账号的三条限制

| 限制 | 说明 |
|---|---|
| 7 天掉签 | 过期后打开会闪退。**不要卸载**,连上电脑刷新一次就好,数据不丢 |
| 最多 3 个 App | 一个免费 Apple ID 同时最多装 3 个 App(测试版算第 2 个);App ID 有 10 个槽位(主 App 和小组件各占 1 个) |
| 没有高级权限 | 推送、iCloud 等免费账号用不了;本 App 全部本地运行,不受影响 |

## 许可证

本项目采用 [MIT License](LICENSE) 开源。
