# self-memo-mobile(随手备忘)

只装在自己 iPhone 上的原生工具 App。App 有 5 个页签:**今日待办**、**宠物进食**、**宠物病史**、**语音备忘**和**设置**,另带桌面小组件、锁屏小组件和锁屏实时活动。

数据全部存在本机。默认不联网,只有在设置里主动配置并启用大模型接口后,才会把照片或音频发给所配的云端服务。

| 项 | 内容 |
|---|---|
| 技术栈 | Swift + SwiftUI;WidgetKit、ActivityKit、AppIntents、EventKit、Vision、Speech |
| 工程 | XcodeGen(`project.yml`),生成的 `MouseMemo.xcodeproj` 不入库。共三个 target:主 App `MouseMemo`、小组件扩展 `MemoWidget`、单元测试 `MouseMemoTests` |
| 三方依赖 | 只有 `sherpa-onnx`(SPM,端侧语音识别)。模型在 App 里按需下载,不占安装包 |
| 最低系统 | iOS 17.0(可配置小组件依赖 iOS 17 的 AppIntents) |
| 出包 | GitHub Actions 免签名出 ipa,在 Windows 上用 AltStore 侧载 |

---

## 功能

### 今日待办(第 1 页签 + 小组件)

待办读自系统「提醒事项」(EventKit),App 自己不存。没给权限时,小组件会显示授权提示。

- **范围**
  - 待办:未完成、且截止日期是今天的提醒(往日逾期的不算)。
  - 已完成:今天完成的提醒;没有完成时间的按截止日算。
- **行样式**
  - 待办:分类色空心圆,带到期时间;逾期的用珊瑚橙标出。
  - 已完成:薄荷绿底打勾,删除线置灰。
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

### 宠物病史(第 3 页签)

- 就诊记录:体检、用药、疫苗驱虫等,附检测报告。
- 报告可以拍照或导入 PDF。用本地文字识别解析化验指标,再逐项校对。
- 化验指标趋势看板。
- 药品包装识别。
- 导出病史报告 PDF。

### 语音备忘(第 4 页签)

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

### 设置(第 5 页签)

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
- **分支命名**:`feature/YYYYMMDD-描述`。

### 目录结构

```
self-memo-mobile/
├── project.yml                        # XcodeGen:主 App、MemoWidget 扩展(含两个 target 共用的文件清单)、单元测试;Test 配置是测试版
├── MouseMemo-Test.entitlements / MemoWidget-Test.entitlements   # 测试版的 App Group(与正式版隔离)
├── Sources/                           # 主 App,按文件名前缀分模块
│   ├── MouseMemoApp.swift             # 入口:5 个页签,外部文件和 URL 的分发
│   ├── TodayView / Memo* / RemindersStore / TodoRowView / ToggleLiveActivityIntent   # 今日待办、实时活动、快捷指令
│   ├── PetFeeding* / Feeding* / Food* / NutritionLabelOCR / PetWeight*   # 宠物进食:档案、记录、识图、体重、建议、报告 PDF
│   ├── PetMedical* / Medical* / LabTrend* / ReportScanner* / MedicineBoxOCR   # 宠物病史:病历、报告扫描识别、趋势、PDF
│   ├── Voice*                         # 语音备忘:录音、增强、端侧/云端转写、说话人、纪要
│   ├── FoodVisionSettings*            # 云端模型配置(识图与语音共用)
│   ├── GlobalDataExport / GlobalDataImport / SettingsView     # 全量导出导入,设置页
│   ├── TransparentBackgroundStore / SlicePickerView           # 小组件透明背景
│   └── DataFileRecovery.swift         # 数据文件保护:损坏留档、保存失败记录、导入快照(两个 target 共用)
├── WidgetSources/                     # 小组件扩展
│   ├── MemoWidgets.swift              # 入口
│   ├── MemoListWidget / MemoWidgetViews / ReminderEntities / ToggleReminderIntent   # 待办小组件、选分类、勾选
│   ├── MemoLiveActivity.swift         # 实时活动与灵动岛
│   └── PetFeedingWidget* / FeedingWidgetIntents   # 进食小组件与快捷记录
├── Tests/MouseMemoTests/              # 单元测试,在 iPhone 模拟器上的 App 里运行
├── Resources/Assets.xcassets/         # 图标:正式版 AppIcon,测试版 AppIcon-Test
└── .github/workflows/
    ├── build.yml                      # 出包:任意分支 push 都触发,功能分支另出测试版 ipa
    └── test.yml                       # 单元测试:任意分支 push 都触发,与出包互不影响
```

---

## 发布流程

iOS App 的编译和签名只能在 macOS 的 Xcode 上做。代码在哪台机器上写都行,出 ipa 交给 GitHub Actions 的免费 macOS 机器,最后回到 Windows 用 AltStore 侧载到手机。

```
功能分支 push → Actions 编译 + 单元测试 → 测试版 ipa 上真机验证
             → 升构建号,推 main → 正式版 ipa → AltStore 覆盖安装
```

1. **推功能分支**:仓库是 `Mianm-l/self-memo-mobile`(public,Actions 免费)。
   - push 到任意分支,都会触发 `build.yml`(出包)和 `test.yml`(单元测试)。
   - 只改了 `*.md` 不会触发。
2. **装测试版**:功能分支编译通过后,那次运行的 artifact 里除了 `MouseMemo-unsigned-ipa`,还有一个 `MouseMemo-test-unsigned-ipa`。
   - 它是独立的 App:名字带「测试」,图标有「测试版」色带,bundle ID 和 App Group 都和正式版不同。
   - 和正式版同装在一台手机上,数据互不相通。
   - 构建号取工作流的运行序号,可以直接覆盖安装上一版测试版。
3. **出正式版**:真机验过之后,升 `project.yml` 里的 `CURRENT_PROJECT_VERSION`,再推 main。
   - 只有 main 的包用来覆盖正式版。没验过的改动进不了正式版,编译错误也不会白白占掉构建号。
4. **下载**:在 Actions 页打开 main 最新一次运行,在底部下载 `MouseMemo-unsigned-ipa`,解压得到 ipa。也可以手动 Run workflow 补跑一次。

## 安装:Windows + AltStore(自动续签)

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
