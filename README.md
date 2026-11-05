<div align="center">

<img src="Resources/AppIcon-1024.png" width="132" alt="SxzSolver" />

# SxzSolver

**原生 macOS 客户端 · 屏幕阅读 → 模型作答 → 手机推送**

[![Swift](https://img.shields.io/badge/Swift-5.9+-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![macOS](https://img.shields.io/badge/macOS-14.0+-000000?style=flat-square&logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Dependencies](https://img.shields.io/badge/dependencies-0-7C6CF0?style=flat-square)](#)
[![Tests](https://img.shields.io/badge/tests-68%20passing-1FA971?style=flat-square)](#-测试)
[![License](https://img.shields.io/badge/license-Personal%20Use-9A93B4?style=flat-square)](#-许可)

以 **CDP 直读**页面文本、零依赖 Swift 实现，整卷多路兜底获取，答案经 LLM 推理后推送到手机。
界面为自定义**粘土风（claymorphism）**设计系统，浅色、柔和、不刺眼。

<img src="docs/screenshots/hero.png" width="720" alt="主窗口" />

</div>

---

## 目录

- [它解决什么](#-它解决什么)
- [界面](#-界面)
- [核心设计](#-核心设计)
  - [四级取数冗余](#四级取数冗余)
  - [限流与取消](#限流与取消)
  - [通知分级](#通知分级)
- [架构](#-架构)
- [设计系统](#-设计系统)
- [快速开始](#-快速开始)
- [测试](#-测试)
- [目录结构](#-目录结构)
- [边界与免责](#-边界与免责)
- [许可](#-许可)

---

## 它解决什么

在看屏幕作答的场景里，真正难的不是"会不会做"，而是三件事：

| 难点 | 本项目的做法 |
|---|---|
| 题面只渲染在屏幕上，截图/OCR 又慢又糊 | 走 **Chromium DevTools Protocol 读 DOM 文本**，不经过图像 |
| 整卷往往只在开考瞬间下发一次 | **四级冗余**：网络监听 / 页面内存 / 只读重放 / 逐题累积 |
| 答案出现在屏幕上会被录屏 | 默认**只推手机**（Bark），界面仅作自审 |

结果：整卷到手后，翻到哪题就推哪题——「第 17 题 → B（404 表示请求的资源不存在）· 置信高」。

---

## 界面

<table>
<tr>
<td width="58%"><img src="docs/screenshots/hero.png" alt="主窗口" /></td>
<td width="42%"><img src="docs/screenshots/settings.png" alt="设置" /></td>
</tr>
<tr>
<td align="center"><sub>主窗口 · 题卡 / 操作条 / 答题卡 / 日志</sub></td>
<td align="center"><sub>设置 · 三字段即用，其余折叠</sub></td>
</tr>
</table>

配色取自柔和粉彩，卡片用双层柔和阴影 + 2pt 描边做「粘土」质感，按钮按下回弹 0.96。
正文墨色 `#3A3355` 对白卡对比度 **12.6:1**，主按钮白字 **5.0:1**，满足 WCAG AA。

---

## 核心设计

### 四级取数冗余

同一份数据，四条互不依赖的读取路径，按可靠性排序、逐级降级：

```mermaid
flowchart LR
  A[L1 网络监听<br/>CDP 全量响应] -->|命中| OK[整卷入库]
  B[L2 页面内存<br/>组件 data] -->|命中| OK
  C[L3 只读重放<br/>接口复述] -->|命中| OK
  D[L4 逐题累积<br/>DOM 文本] -->|命中| OK
  A -.未命中.-> B -.未命中.-> C -.未命中.-> D
```

| 层 | 数据来源 | 何时生效 | 代价 |
|:--:|---|---|---|
| **L1** | 常驻监听所有页面 target，任何携带卷面的响应都收（不认 URL） | 监听早于下发 | 需要时机 |
| **L2** | 页面组件内存里的卷面对象 | 页面渲染过即可 | 依赖框架内部结构，已做通用兜底 |
| **L3** | 用页面自身凭据复述只读接口 | 数据已落库的场景 | 服务端可能拒绝 |
| **L4** | 逐题读取 DOM 文本并累积 | 前三层全挂 | 需要翻页，最多拿到已翻过的题 |

> 跨层判据用**内容指纹**（题号 + 归一化题干 + 选项集合），同卷不重复入库，换卷自动替换。

### 限流与取消

`LLMQueue` 是一个 actor，四维限流 + 双通道 + AIMD：

```
实时题 ──▶ live  (priority 0，预留 1 槽)
整卷题 ──▶ batch (priority 1，主动让位)
                └─▶ 并发闸 / RPS 令牌桶 ─▶ Provider
```

- **429 / 5xx**：指数退避 + 抖动，并发按 AIMD 降一档（**每个请求只降一次**，不按重试次数累加）
- **401 / 403 / 400 / 404**：不重试，立即熔断
- **停止**：清空队列 + 中断在飞请求（`Task` 句柄逐个 cancel），迟到的结果直接作废

### 通知分级

系统事件按「是否必须知道」分三级，避免手机被刷屏：

| 级别 | 事件 | 行为 |
|---|---|---|
| **critical** | 端口断 / 整卷没拿到 / 选项对不上 / 鉴权失败 | 必发，时效性通知 + 响铃，5s 防风暴 |
| **important** | 开始监听 / 整卷捕获·恢复 / 换卷 / 解题完成 / 离开答题页 | 默认发送，90s 去重 |
| **routine** | 接入答题页 / 开始解题 / 单题失败 | 仅「全部」级别发送 |

---

## 架构

```mermaid
flowchart TB
  subgraph UI["SwiftUI 层"]
    V[ContentView] --> C[Components / Theme]
    S[SettingsView] --> C
    M[MenuBarExtra] --> C
  end

  subgraph Core["引擎层"]
    E[Engine<br/>状态机 / 去重 / 审计]
    P[Parser<br/>题面解析 · 对齐]
    SV[Solver]
    Q[LLMQueue<br/>actor]
    PU[Pusher]
    NO[SystemEvent]
  end

  subgraph IO["数据层"]
    CP[Capture<br/>DOM / 内存 / 重放]
    SN[PaperSniffer<br/>多 target 监听]
    CDP[CDPClient + WSClient]
  end

  V --> E
  E --> CP
  E --> SN
  E --> P
  E --> SV
  SV --> Q
  E --> PU
  E --> NO
  CP --> CDP
  SN --> CDP
  CDP -->|WebSocket| T[(目标客户端<br/>调试端口)]
  Q -->|HTTPS| L[(任意 LLM 端点)]
  PU -->|HTTPS| B[(Bark)]
```

**关键不变量**

1. **文本是权威，字母是派生量**：答案只存选项原文，字母每次现算
2. **答案索引按内容哈希**（题干 + 选项集合），换卷复用题号也不会错配
3. **屏幕选项集合与卷面重合 < 80% 时不作答**，改为告警

---

## 设计系统

粘土风（claymorphism）：大圆角、双层阴影、粉彩。全部令牌集中在 `Sources/UI/Theme.swift`。

| 角色 | 色值 | |
|---|---|---|
| 画布 | `#FFF8F2` → `#F2F0FF` | ![canvas](https://img.shields.io/badge/-FFF8F2-FFF8F2?style=flat-square) ![canvas2](https://img.shields.io/badge/-F2F0FF-F2F0FF?style=flat-square) |
| 墨色 | `#3A3355` | ![ink](https://img.shields.io/badge/-3A3355-3A3355?style=flat-square) |
| 次级墨 | `#6A6386` | ![inksoft](https://img.shields.io/badge/-6A6386-6A6386?style=flat-square) |
| 主色 | `#8B7BF7` / `#6E5AE6` | ![p](https://img.shields.io/badge/-8B7BF7-8B7BF7?style=flat-square) ![pd](https://img.shields.io/badge/-6E5AE6-6E5AE6?style=flat-square) |
| 薄荷 | `#74DDB4` | ![mint](https://img.shields.io/badge/-74DDB4-74DDB4?style=flat-square) |
| 桃 | `#FFB59B` | ![peach](https://img.shields.io/badge/-FFB59B-FFB59B?style=flat-square) |
| 黄油 | `#FFD37A` | ![butter](https://img.shields.io/badge/-FFD37A-FFD37A?style=flat-square) |
| 天蓝 | `#8FD3FF` | ![sky](https://img.shields.io/badge/-8FD3FF-8FD3FF?style=flat-square) |

| 维度 | 取值 |
|---|---|
| 圆角 | 卡片 26 · 内块 16 · 芯片 12 · 按钮 capsule |
| 间距 | 4 / 8 / 12 / 16 / 24 / 32（只允许这六档） |
| 字体 | SF Rounded（`.design: .rounded`） |
| 动效 | 弹簧 `response 0.38 / damping 0.72`；按下 `scale 0.96` |

细节见 [`docs/DESIGN-SYSTEM.md`](docs/DESIGN-SYSTEM.md)。

---

## 快速开始

```bash
git clone <repo> && cd sxz-solver-mac

./build.sh                 # 产出 build/SxzSolver.app
./build.sh --test          # 先跑测试（68 条），失败即中断
./build.sh --install       # 装进 /Applications 并启动
./build.sh --debug         # 不优化 + 调试符号
./tools/makeicon.sh        # 改完 AppIcon.svg 重新生成 icns
```

前置：macOS 14+、Xcode 命令行工具（`swiftc` / `iconutil` / `sips`）。**无第三方依赖**，无需 SPM。

首次使用：

1. 打开设置（⌘,）→ 填 LLM（服务商 + Key + 模型，三步）→ 点「测试」
2. 填 Bark 设备 Key → 点「测试推送」
3. 点右上角 ▶ 开始监听 → 翻题即推

---

## 测试

```bash
./build.sh --test        # 对齐 45 + 队列 23 = 68 条
node tools/papercheck.mjs           # 取数链自检（零副作用）
node tools/papercheck.mjs --replay  # 附带重放通道
```

| 套件 | 覆盖 |
|---|---|
| `tools/test` | 题面解析、选项乱序对齐、判断题、内容哈希、集合校验、通知分级 |
| `tools/qtest` | 并发上限、live 优先、409/429 退避、熔断、取消、AIMD |
| `tools/barktest` | 推送载荷、重试、拒绝识别、文案组装 |
| `tools/llmtest` | HTTP 通路、响应路径提取、Solver 端到端 |

---

## 目录结构

```
sxz-solver-mac/
├── Sources/
│   ├── SxzSolverApp.swift      @main · 窗口 / 菜单栏
│   ├── Engine.swift            状态机 · 取数编排 · 去重 · 审计
│   ├── Capture.swift           读屏 / 内存探测 / 只读重放
│   ├── PaperSniffer.swift      多 target 常驻响应监听
│   ├── CDP.swift · WSClient.swift   DevTools Protocol（自研 WS 帧）
│   ├── Parser.swift            题面解析 · 对齐 · 内容哈希
│   ├── Solver.swift · LLMQueue.swift · LLM.swift
│   ├── Pusher.swift            Bark（POST → GET 降级）
│   ├── SystemEvent.swift       通知分级
│   ├── Models.swift · Settings.swift · Logs.swift
│   └── UI/                     Theme · Components · ContentView · SettingsView
├── Resources/                  AppIcon.svg → .icns
├── tools/                      测试源码 · 自检脚本 · 图标生成
├── docs/                       架构 / 设计系统 / 运行手册 / 安全说明
└── build.sh
```

---

## 边界与免责

- 本项目是为**个人学习与自用**编写的本地工具，**不分发、不托管任何考试内容**；仓库内不含题库、答案或服务端凭据（见 [`docs/SECURITY.md`](docs/SECURITY.md)）
- 所有读取都发生在**用户自己的机器与自己登录的会话**内；不破解签名、不修改客户端文件、不注入
- 是否使用、用在什么场合，由使用者自行判断并承担全部责任；请遵守所在平台的考试规则与当地法律
- 代码按「现状」提供，不保证任何场景下的可用性

---

## 许可

**Personal Use License** —— 允许阅读、修改、自用；**禁止再分发、转售或作为服务提供**。
全文见 [LICENSE](LICENSE)。

<div align="center"><sub>Built with Swift · Designed in clay.</sub></div>
