# self-memo-mobile(随手备忘)

只装在自己 iPhone 上的原生工具 App:**读取系统"提醒事项",在 App 和桌面小组件里展示当天的待办与已完成**,纯本地,无网络、无三方依赖、不存储任何数据。

| 项 | 内容 |
|---|---|
| 工程方式 | XcodeGen(`project.yml`,CI 上生成 `MouseMemo.xcodeproj`),主 App + WidgetKit 扩展双 target |
| 最低系统 | iOS 17.0(实机 iOS 27.2 直接可跑;可配置小组件依赖 iOS 17 的 AppIntents) |
| 数据 | 全部来自系统提醒事项(EventKit),本 App 不落盘;权限被拒时小组件显示授权提示 |
| 构建 | GitHub Actions 免签名出 ipa → Windows 上 AltStore 侧载 |

## App 与小组件的功能口径

- **待办**:未完成、且截止日期在今天(不含往日逾期)
- **已完成**:今天内完成的(没有完成时间就用截止日)
- 行样式:待办 = 分类色**空心圆**(+ 到期时间/逾期珊瑚橙标记);已完成 = 薄荷绿底打勾 + 删除线置灰
- **App、桌面小组件、锁屏矩形小组件与锁屏实时活动卡片都可以点击切换完成状态**,实时写回系统提醒事项并互相刷新同步
- **桌面中号组件双模式自适应**:不选分类(「全部」)时自动变为**三栏同屏**展示最多 3 个分类;选单个分类时切换为**左进度环 + 右宽栏列表**
- **锁屏实时活动 + 灵动岛**:纯本地 `ActivityKit`(`pushType: nil`,无需推送权限,免费 Apple ID 侧载可用),头部带多分类余量小圆点,一次展示最多 4 条待办并支持右上角手动刷新;受系统 8 小时限制,已内置「挂起/刷新/关闭锁屏待办」快捷指令动作配合自动化定时续期
- **语音备忘(第 4 页签,默认纯本地离线,可选云端复用)**:面向手持近中场沟通场景,采用 `.measurement` 无门限拾音 + 双遍 `Accelerate/vDSP` 高通去手握噪、2.4kHz 辅音提亮与分段独立响度均衡（2.5 秒局部滑窗 + 18 秒分片归一化）防止多人对话大声压扁小声；支持集成 `sherpa-onnx` 端侧 `SenseVoiceSmall`（int8）离线大模型（App 内按需下载，不占安装包，适合长录音连续识别）、iOS 26+ `SpeechTranscriber` 及苹果分段增强拾音（解决停顿截断吞字），同时支持在设置中一键**共用「宠物进食」已配置的大模型 API Key 与端点**（默认严格关闭）进行云端转写、错词精校与纪要提炼；提供**全文转文字**标签页（重点句高亮、一键标星、全文搜索与编辑）、拼音同音热词与「错词→正词」自动纠偏、声学 MFCC+基频 F0 说话人聚簇与改名/合并、原声/弱声增强双轨回放、要点与行动项提取，以及外部音频导入与 Markdown 复制分享
- **全量数据导出/导入(今日待办 → ⋯)**:导出一次把「宠物进食 / 宠物病史 / 语音备忘」3 个模块打包成单个 `.zip`,按模块分目录(就诊/检验/喂食/体重另附 CSV 供 Excel 分析、语音附逐条转写 Markdown 与原始音频),并带 `manifest.json` 与 `导出说明.md`;可分别关闭音频与病史附件以控制体积。导入从同一入口选择 `.zip`,按 backup JSON 恢复三类数据,病史附件与语音音频一并落盘,支持全量覆盖或按 ID 合并。系统「提醒事项」由 iCloud/系统自身同步,App 只读取,不纳入备份

- 小组件每 30 分钟向系统申请刷新(实际频率由 iOS 预算调度),点非按钮空白处跳系统"提醒事项"
- 小组件可配置:长按小组件 → 编辑 → 选分类;**每个分类可以单独添加一个小组件**,不选分类则显示全部

## 为什么这么绕?

iOS 原生 App 的编译签名工具 Xcode 只在 macOS 上有。本项目代码在任何机器上都能写,
但"出 ipa"这一步放在 GitHub 的免费 macOS 云机器(GitHub Actions)上完成,
最后回到 Windows 用 AltStore 侧载装进手机。

## 步骤一:推到 GitHub,自动出 ipa

1. 远程仓库:`Mianm-l/self-memo-mobile`(public,Actions 免费)。
2. push 到 main 自动触发 `.github/workflows/build.yml`;纯 `*.md` 改动不触发(paths-ignore)。
3. Actions 页最新一次运行底部下载 artifact `MouseMemo-unsigned-ipa`,解压得 ipa;
   或手动 Run workflow 补跑。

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
5. 覆盖安装更新版本:同 bundle id 直接侧载新 ipa 即可,数据不丢(本 App 本来也不存数据)。

## 免费账号的三条规则(重要)

| 规则 | 说明 |
|---|---|
| 7 天掉签 | 过期打开闪退。**不要卸载**,连电脑刷新一次即可,数据不丢 |
| 最多 3 个 | 一个免费 Apple ID 同时最多 3 个 App;App ID 槽位 10 个 |
| 无高级权限 | 推送、iCloud 等免费用不了;本 App 全本地,不受影响 |

## 二次开发

- `Sources/`:主 App(MouseMemoApp 入口、TodayView 今日列表、MemoAppShortcuts 快捷指令)+ 共享层(RemindersStore、TodoRowView、MemoActivityAttributes、MemoLiveActivityManager、ToggleLiveActivityIntent,双 target 共用)
- `WidgetSources/`:小组件与实时活动(MemoWidgets 入口、PickReminderList 配置 intent、MemoProvider 时间线、MemoWidgetView 桌面/锁屏小组件、MemoLiveActivity 锁屏实时活动与灵动岛、ToggleReminderIntent 小组件勾选)
- 改口径(比如"当天"的定义、行数上限、刷新间隔)就在 RemindersStore / MemoListWidget / MemoLiveActivityManager 里调
- 改完 `git push` → Actions 出新 ipa → AltStore 覆盖安装

## 目录结构

```
self-memo-mobile/
├── project.yml                        # XcodeGen:主 App + MemoWidget 扩展
├── Sources/
│   ├── MouseMemoApp.swift             # 入口
│   ├── TodayView.swift                # 今日待办列表 + 实时活动控制 + 权限引导
│   ├── MemoAppShortcuts.swift         # 快捷指令(挂起/刷新/关闭锁屏实时活动)
│   ├── RemindersStore.swift           # EventKit 读写与合并摘要(双 target 共用)
│   ├── TodoRowView.swift              # 圆圈语义行视图(双 target 共用)
│   ├── MemoActivityAttributes.swift   # 实时活动数据模型(双 target 共用)
│   ├── MemoLiveActivityManager.swift  # 实时活动生命周期管理(双 target 共用)
│   └── ToggleLiveActivityIntent.swift # 实时活动卡片交互 Intent(双 target 共用)
├── WidgetSources/
│   ├── MemoWidgets.swift              # WidgetBundle 入口
│   ├── ReminderEntities.swift         # 分类实体 + 动态选项查询
│   ├── MemoListWidget.swift           # 意图配置 + 时间线 Provider
│   ├── MemoWidgetViews.swift          # 桌面/锁屏小组件视图
│   ├── MemoLiveActivity.swift         # 锁屏实时活动 + 灵动岛视图
│   └── ToggleReminderIntent.swift     # 小组件勾选 Intent
├── Resources/Assets.xcassets/         # App 图标
└── .github/workflows/build.yml        # 云端构建流水线
```
