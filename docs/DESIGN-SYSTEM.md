# 设计系统 · 粘土风（Claymorphism）

浅色、柔和、成瘾性低——考试/自习这类长时间盯屏的场景，深色玻璃面板会让人紧张，纯白又太刺眼。

## 1. 色板

| Token | 值 | 用途 |
|---|---|---|
| `canvasA` → `canvasB` | `#FFF8F2` → `#F2F0FF` | 窗口底色（奶油 → 淡紫） |
| `card` / `cardSoft` | `#FFFFFF` / `#FBF8FF` | 卡片 / 内嵌凹槽 |
| `edge` / `edgeStrong` | `#EDE5FB` / `#DDD2F5` | 2pt 描边 |
| `ink` / `inkSoft` / `inkFaint` | `#3A3355` / `#6A6386` / `#9A93B4` | 正文 / 次级 / 辅助 |
| `primary` / `primaryDeep` | `#8B7BF7` / `#6E5AE6` | 主色（深色用于按钮填充） |
| `mint` / `peach` / `butter` / `sky` | `#74DDB4` / `#FFB59B` / `#FFD37A` / `#8FD3FF` | 粉彩点缀 |
| `high` / `medium` / `low` | `#1FA971` / `#D9861B` / `#D94C5C` | 置信度 |

背景另有三团柔光（桃 / 天蓝 / 薄荷，`blur 90–110`）+ 22pt 圆点网格（透明度 0.13）。

## 2. 形状与层次

- **圆角同心**：卡片 26 → 内块 16 → 芯片 12（`内半径 ≈ 外半径 − 内边距`）
- **粘土质感**：`clayCard()` = 白底 + 柔紫外阴影（`shade 16%`，radius `lift×1.9`）+ 顶部白色高光渐变 + 2pt 淡紫描边
- **内嵌**：`clayInset()` 用 `cardSoft` 底 + 同款描边，比卡片"低一层"
- **投影克制**：只有卡片、按钮、置信格子有阴影，正文和日志不加

## 3. 字号与字重

| 角色 | 规格 |
|---|---|
| 品牌 | SF Rounded 21 / bold |
| 分组标题 | 18 / bold |
| 题干 | 15 / medium，行距 +5 |
| 选项 | 14 / regular，行距 +3 |
| 芯片 | 11.5 / semibold |
| 辅助 | 11 / medium |
| 日志 | 11 / monospace |

数字一律 `monospacedDigit()`，避免计时/计数跳动。

## 4. 组件

| 组件 | 规格 |
|---|---|
| `ClayButton` | 胶囊 + 顶部高光条 + 同色投影；按下 `scale 0.96`；四种：primary/mint/peach/ghost |
| `IconButton` | 36×36 圆底 + 描边；主操作紫底白字 |
| `Chip` | 粉彩底 16% + 同色 45% 描边 + **墨色文字**（浅底不用浅字） |
| `OptionRow` | A/B/C/D 圆形徽章；建议项 lilac 底 + lilac 描边 + 外发光 |
| `QuestionCard` | 渐变题号胶囊 + 题型/分值/置信三色芯片 |
| `AnswerGrid` | 34×26 圆角格；置信度色底；悬停 `scale 1.08` |
| `StatusDot` | 9px 圆点 + 白描边；等待态呼吸扩散 |
| `LogPanel` | 等宽 11pt，级别着色（info/ok/warn/error） |

## 5. 动效

| 场景 | 曲线 |
|---|---|
| 状态切换 / 卡片出现 | `spring(response: 0.38, dampingFraction: 0.72)` |
| 悬停 / 按下 | `spring(0.24, 0.78)` |
| 强调（新题上滑） | `spring(0.46, 0.62)` |

不要给布局属性做动画（宽高/位置），只动 `scale / opacity / offset`。

## 6. 对比度（WCAG AA 自检）

| 组合 | 比值 |
|---|---|
| `ink` / `card` | 12.6:1 ✅ AAA |
| `inkSoft` / `card` | 5.4:1 ✅ AA |
| 白字 / `primaryDeep` | 5.0:1 ✅ AA |
| `ink` / 粉彩芯片底 | ≥7:1 ✅ |
| `inkFaint` / `card` | 3.1:1 ⚠️ 仅限 11pt 辅助文案，正文不用 |

## 7. 反模式

- 不要在浅色底上用浅色文字（原版芯片的教训）
- 不要混用玻璃/扁平/粘土三种材质
- 不要用 emoji 当结构图标（统一 SF Symbols）
- 不要给同一层级混合两种描边粗细
