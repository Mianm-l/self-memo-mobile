# self-memo-mobile(随手备忘)

只装在自己 iPhone 上的原生工具 App,共 6 个页签:**今日待办**(读取系统"提醒事项",在 App 和桌面小组件里展示当天的待办与已完成)、**宠物进食**、**遛狗**、**宠物病史**、**语音备忘**、**设置**。数据全部留在本机;默认纯本地,只有在设置里主动配置并启用大模型接口后,才会把照片或音频发给所配的云端服务。

| 项 | 内容 |
|---|---|
| 工程方式 | XcodeGen(`project.yml`,CI 上生成 `MouseMemo.xcodeproj`),主 App + WidgetKit 扩展双 target;唯一三方依赖 `sherpa-onnx`(端侧语音识别,模型在 App 内按需下载,不占安装包) |
| 最低系统 | iOS 17.0(实机 iOS 27.2 直接可跑;可配置小组件依赖 iOS 17 的 AppIntents) |
| 数据 | 待办来自系统提醒事项(EventKit),App 不落盘,权限被拒时小组件显示授权提示;进食、病史、语音备忘、遛狗存本机(App 共享容器里的 JSON + 路线/附件/音频文件),可在设置页全量导出/导入 |
| 构建 | GitHub Actions 免签名出 ipa → Windows 上 AltStore 侧载;push 到任意分支都会编译,正式出包走 main |

## App 与小组件的功能口径

- **待办**:未完成、且截止日期在今天(不含往日逾期)
- **已完成**:今天内完成的(没有完成时间就用截止日)
- 行样式:待办 = 分类色**空心圆**(+ 到期时间/逾期暖琥珀标记);已完成 = 薄荷绿底打勾 + 删除线置灰,默认折叠在视图条右侧「已完成 N」胶囊里,可展开查看
- **App、桌面小组件、锁屏矩形小组件与锁屏实时活动卡片都可以点击切换完成状态**,实时写回系统提醒事项并互相刷新同步
- **桌面中号组件双模式自适应**:不选分类(「全部」)时自动变为**三栏同屏**展示最多 3 个分类;选单个分类时切换为**左进度环 + 右宽栏列表**
- **锁屏实时活动 + 灵动岛**:纯本地 `ActivityKit`(`pushType: nil`,无需推送权限,免费 Apple ID 侧载可用),头部带多分类余量小圆点,一次展示最多 4 条待办并支持右上角手动刷新;受系统 8 小时限制,已内置「挂起/刷新/关闭锁屏待办」快捷指令动作配合自动化定时续期
- **宠物进食(第 2 页签)**:多宠物档案、进食项目库(比例换算 / 单一原料)与按天×餐次的进食记录;拍照识食估算克重与热量、识别食品营养标签(默认本地文字识别,可选云端视觉模型);体重记录与趋势、按最新营养数据重算历史记录、缺口喂食建议、进食报告 PDF 导出;桌面小组件展示当日进度,并支持快捷记一笔
- **宠物病史(第 4 页签)**:体检、用药、疫苗驱虫等就诊记录与检测报告;报告可拍照或导入 PDF,用本地文字识别解析化验指标并逐项校对,另有化验指标趋势看板、药品包装识别与病史报告 PDF 导出;用药的开始日期和停药日期都能手工改(停药日期限制在开始日期到当天之间)
- **遛狗(第 3 页签)**:三种来源一视同仁——**Apple Watch 自动导入(主)**:给狗戴的表录「户外步行」,回家连上手机后 App 从 Apple 健康读训练和路线,自动导入并可撤销;和手机或补录记录时间重叠达 60% 自动合并,不满足条件的进候选行等人点。**手机定位(次)**:点「开始遛狗」记录,只申请「使用期间」权限,后台持续定位靠 `location` 后台模式;20 分钟无位移自动结束,每 30 秒存检查点崩溃可恢复;合格定位始终没有确认到位移(如一直原地或定位未更新)时不保存 0 米空记录,删除占位会话并转手动补录(时长已填好);进行中面板显示定位精度,位置连续 45 秒几乎不动提示「位置未更新」。**手动补录(兜底)**。定位样本经聚合器算成距离、停留、速度分区(静止/低速/中速/高速)和抽稀路线,车速段(>21 km/h)不计距离但留在时长里。按天看记录与逐分钟速度曲线,统计页看日/周/月、轨迹重叠单图;「没遛」标记区分没记录和确实没遛;和这只狗自己的基线比,给出活动下降、强度下降、活动和进食同减等非诊断性提示;能量结余卡以 MER 为锚估算,带个体校准;用药上下文只并列陈述近期开始/停用的药。设置页可绑定手表(哪块表、戴在哪只狗身上)、测试读取、管理忽略过的训练
- **语音备忘(第 5 页签,默认纯本地离线,可选云端复用)**:面向手持近中场沟通场景,采用 `.measurement` 无门限拾音 + 双遍 `Accelerate/vDSP` 高通去手握噪、2.4kHz 辅音提亮与分段独立响度均衡（2.5 秒局部滑窗 + 18 秒分片归一化）防止多人对话大声压扁小声；支持集成 `sherpa-onnx` 端侧 `SenseVoiceSmall`（int8）离线大模型（App 内按需下载，不占安装包，适合长录音连续识别）、iOS 26+ `SpeechTranscriber` 及苹果分段增强拾音（解决停顿截断吞字），同时支持在设置中一键**共用「宠物进食」已配置的大模型 API Key 与端点**（默认严格关闭）进行云端转写、错词精校与纪要提炼；提供**全文转文字**标签页（重点句高亮、一键标星、全文搜索与编辑）、拼音同音热词与「错词→正词」自动纠偏、声学 MFCC+基频 F0 说话人聚簇与改名/合并、原声/弱声增强双轨回放、要点与行动项提取，以及外部音频导入与 Markdown 复制分享
- **全量数据导出/导入(设置 → 数据与备份)**:导出一次把「宠物进食 / 宠物病史 / 语音备忘」3 个模块打包成单个 `.zip`,按模块分目录(就诊/检验/喂食/体重另附 CSV 供 Excel 分析、语音附逐条转写 Markdown 与原始音频),并带 `manifest.json` 与 `导出说明.md`;可分别关闭音频与病史附件以控制体积。导入从同一入口选择 `.zip`,按 backup JSON 恢复三类数据,病史附件与语音音频一并落盘,支持全量覆盖或按 ID 合并;全量覆盖时被移出的附件与音频会先留作快照(保留 7 天),确认弹窗会写明备份包没带附件或音频时将移出多少。系统「提醒事项」由 iCloud/系统自身同步,App 只读取,不纳入备份
- **设置(第 6 页签)**:全量数据导出/导入、喂食与病史的单独备份、进食报告 PDF 导出、小组件透明背景、云端模型设置(识图与语音共用一份配置,API Key 存 Keychain)、遛狗分组(设置手表、手机定位诊断、遛狗定位诊断开关与导出原始定位样本);数据文件损坏留档或保存失败时,提示也显示在这一页顶部

- 小组件每 30 分钟向系统申请刷新(实际频率由 iOS 预算调度),点非按钮空白处跳系统"提醒事项"
- 小组件可配置:长按小组件 → 编辑 → 选分类;**每个分类可以单独添加一个小组件**,不选分类则显示全部

## 为什么这么绕?

iOS 原生 App 的编译签名工具 Xcode 只在 macOS 上有。本项目代码在任何机器上都能写,
但"出 ipa"这一步放在 GitHub 的免费 macOS 云机器(GitHub Actions)上完成,
最后回到 Windows 用 AltStore 侧载装进手机。

## 步骤一:推到 GitHub,自动出 ipa

1. 远程仓库:`Mianm-l/self-memo-mobile`(public,Actions 免费)。
2. push 到任意分支都会触发 `.github/workflows/build.yml`(编译出包)和 `.github/workflows/test.yml`(单元测试);纯 `*.md` 改动不触发(paths-ignore)。
3. **出包的顺序**:先把改动推到一个功能分支(按仓库规范命名 `feature/YYYYMMDD-描述`)。Actions 编译通过后,这次运行里除了 `MouseMemo-unsigned-ipa` 还会多一个 **`MouseMemo-test-unsigned-ipa`(测试版)**:它是独立的 App——名字带「测试」、图标有「测试版」色带、bundle ID 和 App Group 都和正式版不同,装到手机上和正式版并存、数据互不相通,还能直接覆盖安装上一版测试版。先装测试版上真机验。
4. 真机验过之后,再升 `project.yml` 里主 App 的 `CURRENT_PROJECT_VERSION`,推 main 出正式包。只有 main 的包用来覆盖正式版,这样没验过的改动进不了正式版,编译错误也不会白烧构建号。
5. Actions 页 main 最新一次运行底部下载 artifact `MouseMemo-unsigned-ipa`,解压得 ipa;
   或手动 Run workflow 补跑。测试版在功能分支那次运行的底部下载,文件名带 `test`。

## 步骤二:Windows 上侧载安装(AltStore,自动续签)

1. 电脑装 Apple 设备驱动:官网版 iTunes(已装,D 盘;新版不含 Bonjour,Wi-Fi 发现需补 Bonjour,USB 不受影响)。
2. AltServer 装在 `D:\Program Files\AltServer`,开机自启(Startup 快捷方式);其 MSI 不认 INSTALLDIR,
   由"默认位安装 → move 到 D 盘 → mklink /J 回原路径"实现。
3. **Windows 版 AltServer 托盘没有 Sideload .ipa 入口**(那是 macOS 版的)。
   Windows 侧载走手机端:ipa 传到手机"文件"(微信文件传输助手即可)→
   手机 AltStore → My Apps → `+` → 选 ipa → Apple ID(2FA 账号用 App 专用密码)。
   全程需 USB 连接或同一 Wi-Fi 且 AltServer 在运行。
4. 首次安装要信任开发者:设置 → 通用 → VPN与设备管理 → Apple ID → 信任;
   并开启开发者模式(设置 → 隐私与安全性 → 开发者模式 → 重启后 60 秒内点"启用")。
5. 覆盖安装更新版本:同 bundle id 直接侧载新 ipa 即可,数据不丢(本机数据在 App 共享容器里,覆盖安装不受影响)。

## 步骤二备选:TestFlight 分发(2026-12-16 起,测试版走这条)

AltStore 免费签名的结构性限制:**重签时 entitlements 完全来自 provisioning profile,而 AltServer 注册 App ID
只开 App Group**(源码 `UpdateAppIDFeatures` 的 TODO),所以 HealthKit 永远带不上——遛狗的手表导入
读健康必报 `Missing com.apple.developer.healthkit entitlement`。付费开发者账号(¥688/年)下的 TestFlight
由 Apple 重签,entitlements 完整保留,还顺带免掉 7 天掉签。

1. 注册 Apple Developer Program;ASC → 用户和访问 → 集成 → App Store Connect API,生成密钥(角色「App 管理员」),
   下载 .p8。
2. ASC 给 `com.mouse.memo.MouseMemo.test` 建 App 记录(bundle ID 对上即可,名字可自取)。
3. 仓库 Settings → Secrets 配 4 个值:`ASC_KEY_P8`(.p8 整份内容)、`ASC_KEY_ID`、`ASC_ISSUER_ID`、`ASC_TEAM_ID`。
4. 手动触发 Actions →「上传 TestFlight」:云签名归档 + 直传,构建号用运行序号(重传可手动输入新号)。
5. 自己的 Apple ID 加进 ASC「用户和访问」,TestFlight 内测组勾上;手机装 TestFlight 接邀请装包。
6. 构建上架后 90 天过期,过期前重跑一次工作流;ASC 处理约 5–15 分钟,装前先全量导出一次数据
   (装 TestFlight 版会顶掉 AltStore 装的同 bundle ID 测试版)。

## 免费账号的三条规则(重要)

| 规则 | 说明 |
|---|---|
| 7 天掉签 | 过期打开闪退。**不要卸载**,连电脑刷新一次即可,数据不丢 |
| 最多 3 个 | 一个免费 Apple ID 同时最多 3 个 App(测试版算第 2 个);App ID 槽位 10 个(主 App 和小组件各占 1 个) |
| 无高级权限 | 推送、iCloud 等免费用不了;本 App 全本地,不受影响 |

## 二次开发

- `Sources/`:主 App,按文件名前缀分模块——`MouseMemoApp` / `TodayView` / `Memo*` / `RemindersStore` / `TodoRowView` 是待办、锁屏实时活动与快捷指令;`PetFeeding*` / `Feeding*` / `Food*` / `NutritionLabelOCR` / `PetWeight*` 是宠物进食;`PetMedical*` / `Medical*` / `LabTrend*` / `ReportScanner*` / `MedicineBoxOCR` 是宠物病史;`Voice*` 是语音备忘;`GlobalDataExport` / `GlobalDataImport` / `SettingsView` / `SettingsComponents` 是全量导出导入与设置页
- 双 target 共用的文件在 `project.yml` 的 `MemoWidget.sources` 里逐个列出(`RemindersStore`、`PetFeedingStore`、`PetWeightModels`、`DataFileRecovery` 等),改这些文件时要保证在小组件 target 里也能编译
- `WidgetSources/`:小组件与实时活动(MemoWidgets 入口、PickReminderList 配置 intent、MemoProvider 时间线、MemoWidgetView 桌面/锁屏小组件、MemoLiveActivity 锁屏实时活动与灵动岛、ToggleReminderIntent 小组件勾选、PetFeedingWidget 进食小组件与 FeedingWidgetIntents 快捷记录)
- 改口径(比如"当天"的定义、行数上限、刷新间隔)就在 RemindersStore / MemoListWidget / MemoLiveActivityManager 里调
- 改完先推功能分支,Actions 编译通过后出测试版 → 真机验过再升构建号推 main → AltStore 覆盖安装正式版
- 单元测试在 `Tests/MouseMemoTests/`,覆盖体重判定、缺口建议、备份解码、营养标签数字解析这些纯逻辑;样例一律用虚构数据(仓库是公开的),改判定规则或备份字段时同步补用例
- 测试版用 `project.yml` 的 `Test` 构建配置:bundle ID `com.mouse.memo.MouseMemo.test`、App Group `group.com.mouse.memo.MouseMemo.test`、URL scheme `mousememo-test`,entitlements 在根目录的 `MouseMemo-Test.entitlements` / `MemoWidget-Test.entitlements`。App Group 和 scheme 由构建变量 `MOUSEMEMO_APP_GROUP` / `MOUSEMEMO_URL_SCHEME` 写进 Info.plist,代码从 Info.plist 读取(`TransparentBackgroundStore`);要改测试版的标识,构建变量、entitlements 两处一起改

## 目录结构

```
self-memo-mobile/
├── project.yml                        # XcodeGen:主 App + MemoWidget 扩展(含双 target 共用文件清单);Test 配置是测试版
├── MouseMemo-Test.entitlements / MemoWidget-Test.entitlements   # 测试版的 App Group(与正式版隔离)
├── Sources/                           # 主 App,按文件名前缀分模块
│   ├── MouseMemoApp.swift             # 入口:6 个页签、自绘 6 项底部标签栏(绕开系统 5 页签上限)与外部文件/URL 分发
│   ├── AppTheme.swift                 # 全局 Design Token(语义色/圆角/间距/底部安全区)与 appCard、AppBadge 等通用样式(双 target 共用)
│   ├── TodayView / Memo* / RemindersStore / TodoRowView      # 今日待办、锁屏实时活动、快捷指令
│   ├── PetFeeding* / Feeding* / Food* / NutritionLabelOCR / PetWeight*   # 宠物进食:档案、记录、识图、体重、建议、报告 PDF
│   ├── PetMedical* / Medical* / LabTrend* / ReportScanner* / MedicineBoxOCR   # 宠物病史:病历、报告扫描识别、趋势、PDF
│   ├── Voice*                         # 语音备忘:录音、增强、端侧/云端转写、说话人、纪要
│   ├── GlobalDataExport / GlobalDataImport / SettingsView / SettingsComponents   # 全量导出导入与设置页(统一图标框/状态行/异常卡/三段式弹窗组件)
│   ├── TransparentBackgroundStore / SlicePickerView           # 小组件透明背景
│   └── DataFileRecovery.swift         # 数据文件保护:损坏留档、保存失败记录、导入快照(双 target 共用)
├── WidgetSources/                     # 小组件扩展:待办小组件、锁屏实时活动、进食小组件与快捷记录;WidgetTheme.swift 为组件共用 Token(进度环/进度条/徽标/透明可读底色)
├── Tests/MouseMemoTests/              # 单元测试:跑在 iPhone 模拟器上的 App 里,样例为虚构数据
├── Resources/Assets.xcassets/         # App 图标(正式版 AppIcon,测试版 AppIcon-Test)
├── .github/workflows/build.yml        # 云端构建流水线(任意分支 push 触发;功能分支另出测试版 ipa)
├── .github/workflows/testflight.yml   # TestFlight 上传(手动触发;云签名直传 ASC,见步骤二备选)
└── .github/workflows/test.yml         # 单元测试流水线(任意分支 push 触发,与出包互不影响)
```
