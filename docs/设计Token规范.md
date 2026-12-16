# 设计 Token 与视觉规范

> 落地文件：`Sources/AppTheme.swift`（App 与 MemoWidget 共用，已在 `project.yml` 的 MemoWidget sources 里登记）。
> 首屏样板：`Sources/PetFeedingView.swift`（宠物进食主页）与 `Sources/PetWeightCard.swift`。

## 1. 语义色 Token

| Token | 色值 | 用途 |
|---|---|---|
| `AppTheme.brand` | `#2563EB` 克制钴蓝 | 主按钮、选中态、当前进度环/活跃指示；**不再**表示「未达标 / 差值」 |
| `AppTheme.success` | `#10B981` 薄荷绿 | 达标、完成勾选、正常状态、已同步 |
| `AppTheme.warning` | `#F59E0B` 暖琥珀 | 超热量 / 超时 / 需确认 / 旧营养数据提示 |
| `AppTheme.danger` | `#EF4444` 珊瑚红 | 删除、停止记录、高危异常 |
| `AppTheme.medical` | `#8B5CF6` 柔和紫 | 医疗 / 用药 |
| `AppTheme.deviceBadge` | `#64748B` 冷灰 | 手表 / 手机 / 补录等来源徽标，与琥珀警示区分 |
| `AppTheme.neutralData` | `systemGray2` | 未达标 / 中性数据（状态圆点、趋势柱） |

色底统一用 `AppTheme.soft(color, opacity:)`（默认 14%）。

## 2. 表面、圆角与间距

| Token | 值 | 说明 |
|---|---|---|
| `pageBackground` / `cardBackground` / `innerFill` | 系统语义色 | 页面分组底 / 卡片浮层 / 内嵌填充 |
| `cardRadius` | 20pt | 大卡片：Hero 卡、主功能卡、餐次/汇总大卡 |
| `innerRadius` | 14pt | 内嵌块 / 子卡 / 提示条 |
| 胶囊 / 徽标 / 按钮 | `Capsule()` | 不再混用 14 / 12 / 11 / 10 多套圆角（10pt 仅保留给小控件） |
| `cardPadding` / `innerPadding` / `sectionSpacing` | 16 / 12 / 14 | 卡片内边距 / 内嵌内边距 / 区块间距 |
| `tabBarClearance` | 84pt | 所有 `NavigationStack` 压栈二级页滚动内容底部预留（`.appTabBarBottomInset()`） |

## 3. 控件

- `.appCard()`：大卡片容器（20pt 连续圆角 + 16pt 内边距 + 卡片底色）。
- `.appInnerCard(padding:fill:)`：内嵌块容器（14pt 连续圆角 + 12pt 内边距）。
- `AppBadge(text:color:font:)`：胶囊徽标（语义色 14% 底 + 语义色文字）。
- `AppTintedCapsuleButtonStyle(tint:)`：胶囊次按钮（浅底 + 语义色文字）。
- 每块区域最多 1 个主按钮（填充）+ 1 个次按钮（轻描边/浅底），其余动作收进 `⋯` 菜单。

## 4. 宠物进食主页重设计

节奏：顶部上下文（宠物切换 + 日期条 + 轻量旧数据提醒）→ 热量 Hero 卡 → 晚间缺口建议 → 早/午/晚餐与加餐 → 身体与趋势（体重卡 + 近 7 天热量趋势）。

- **Hero 卡**：左侧 86pt 主进度环（品牌蓝，表示当前进度）+「已摄入 / 目标 kcal」大字 + 状态文案（达标绿 / 超限琥珀 / 未达标弱化为次要文字）；下方总重、蛋白、脂肪、碳水胶囊（小色点区分）；底部「+ 记一笔」主按钮 +「拍照识食」次按钮 + `⋯` 菜单（复制昨日记录 / 从相册选图识食 / 打开识食面板）。
- **晚间智能补给**：仅 17 点后且当天有缺口时出现；缺口明显给 1–2 条建议 +「+ 记入餐次」；接近目标收成单行轻提示条。
- **餐次卡**：餐次名 + 小计胶囊 + 右侧「+ 记」胶囊按钮；记录行把食物名、热量、克重放在第一视觉层，营养拆解与备注降为第二行次要信息。
- **身体与趋势**：体重卡（有效体重 + 趋势 + 记体重，次按钮为浅底胶囊）+ 近 7 天柱状图（达标绿 / 超限琥珀 / 未达标中性灰，点柱联动日期）。
