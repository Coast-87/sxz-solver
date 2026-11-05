# 架构说明

> 面向改造者的实现细节。想看"怎么用"请回 [README](../README.md)。

## 1. 分层

```
UI (SwiftUI)              纯展示 + 用户动作，不做业务判断
  └ Engine (@MainActor)   状态机 / 编排 / 去重 / 审计 / 持久化
      ├ Capture           读屏 · 内存探测 · 只读重放
      ├ PaperSniffer      多 target 常驻响应监听
      ├ Parser            题面解析 · 选项对齐 · 内容哈希
      ├ Solver → LLMQueue 并发调度 + 重试 + 熔断
      └ Pusher            手机推送
I/O 层：CDPClient + WSClient（自研 WebSocket 帧） / URLSession
```

`Engine` 是唯一持有可变状态的地方（`@Published`），其余组件要么是纯函数（`Parser`），要么是无状态客户端（`CDPClient` / `Pusher`）。

## 2. 数据流

```mermaid
sequenceDiagram
  participant C as 目标客户端页面
  participant S as PaperSniffer
  participant E as Engine
  participant Q as LLMQueue
  participant P as Pusher

  S->>C: Network.enable（每 2s 扫 target，新页面自动挂上）
  C-->>S: 响应体含整卷
  S->>E: absorbPaper(paper, source)
  E->>E: 内容指纹判同 → 入库 / 合并
  E->>C: Runtime.evaluate 读当前题（1s 轮询）
  E->>E: 对齐（文本 → 屏幕字母）
  E->>Q: submit(lane: live)
  Q-->>E: 答案（选项原文 + 置信度）
  E->>P: 推「第 N 题 → C」
```

## 3. 取数四层

| 层 | 实现 | 失败特征 |
|:--:|---|---|
| L1 | `PaperSniffer`：给每个 http(s) page target 各开一条 CDP 会话，`Network.enable`，按**响应体特征**（含卷面字段）识别，不认 URL | 监听晚于下发 |
| L2 | `Capture.readPaperFromMemory`：从 `#app._vnode.component` 组件树 / 元素实例链 / `__vue_app__` 找组件 data 里的卷面对象，先按已知键名、再对 data 做「任何带卷面字段的对象」兜底扫描 | 页面未渲染过 |
| L3 | `Capture.readPaperByReplay`：用页面自身 cookie + 身份头复述只读接口 | 服务端按业务状态拒绝 |
| L4 | `Engine.screenAccum`：逐题 DOM 文本累积 | 用户不翻页 |

跨层判同：`Parser.paperHash` = 题号 + 归一化题干 + 排序后的选项集合。
**同哈希视为同卷**（不重复落盘），不同则按题干去重合并。

## 4. 状态机

```
idle ──start──▶ waitingPage ──接入──▶ running
  ▲                 │                    │
  └────stop─────────┴────────────────────┘
                                    接入失败 3 次 → failed
答题页消失 30s → waitingPage（清空当前题）
```

## 5. 队列（`LLMQueue`，actor）

- **入队**：`submit(lane:system:user:)`，带取消处理（`withTaskCancellationHandler`），排队中取消立刻失败
- **调度**：优先级小根堆（live=0 / batch=1）+ 并发闸 + RPS 令牌桶；batch 上限 = `limit - 1`（给 live 留位）
- **执行**：`execute` 带重试与指数退避；**AIMD 每个请求只降一档**（原来按重试次数累加，会被打到底）
- **收尾**：`finish` 只记指标与熔断，不重复降并发；取消不计失败
- **看门狗**：排队 120s 未执行 → `queueTimeout`
- **停止**：`cancelAll()` 清空排队 + cancel 在飞任务 + 复位熔断/令牌桶

## 6. 答案索引

键 = `q` + djb2(归一化题干 + 排序后的选项集合)，判断题剔除「正确/错误」这类判断词，
保证「屏幕题」与「卷面题」算出同一个键。换卷复用题号也不会错配。

旧版 `answers.json`（题号键）在启动时按「题号 → 题干」两级归位并去重，**没有卷面时只加载不归位**。

## 7. 持久化

| 文件 | 内容 |
|---|---|
| `paper.json` | 整卷（题号 / 题型 / 分值 / 题干 / 选项） |
| `answers.json` | 答案（按内容键）+ 题干摘要，可手工编辑 |
| `logs/engine-<date>.log` | 运行日志，2 MB 轮转、30 天清理 |
| `logs/history.log` | 推送审计 |
| `logs/api-trace-<date>.jsonl` | 接口抓包（排障用，默认开，含 Cookie，仅本机） |

密钥（LLM Key / Bark Key）走 Keychain（service `com.sxz.solver`），不落 UserDefaults。

## 8. 线程模型

- `Engine` 标 `@MainActor`：所有 `@Published` 写入都在主线程
- 后台任务发布前先快照 `paper` / `answers`，避免跨线程读 `@Published`
- `LLMQueue` / `CDPClient` / `PaperSniffer` 为 `@unchecked Sendable`，内部各自加锁
- 取消路径统一：`Task.cancel()` → 传输层抛错 → `execute` 判定 `Task.isCancelled` → 结果作废
