# 一页备忘 · SxzSolver 运行手册

> 面向"下一场考试怎么用、出问题看哪"。设计细节见 `DESIGN.md` §26。

## 1. 开考前置（缺一不可）

```bash
# ① 客户端必须带调试端口（进考场之前）
open -a /Applications/ShixizhiClient.app --args --remote-debugging-port=9222

# ② 确认端口活着
curl -s http://127.0.0.1:9222/json/version | head -3
```

- **必须用 `open -a`**，直接 exec 二进制会让 TCC 把责任进程记成 shell，摄像头授权失败 → 过不了开考关卡
- 客户端已在考试中时**不要重启它**（会重新上报设备指纹，可能触发重新签到）

## 2. 开考三步

1. SxzSolver 点 **▶ 开始监听**（嗅探器挂到所有页面）
2. 进考场 → 点「开始答题」
3. 翻题，照手机推送选

> 顺序反了也不会丢卷（L2 内存兜底），但会少一次 L1 的确定性。

## 3. 四层发卷冗余 · 触发条件与日志关键字

| 层 | 通道 | 什么时候生效 | 日志关键字 |
|---|---|---|---|
| **L1** | CDP 全量响应监听 | 监听早于「开始答题」 | `卷源命中 · startExam · 60 题` |
| **L2** | 页面内存 `examininfo` | 答题页已渲染（无论何时） | `冗余补卷成功 · 内存/vnode-root · 60 题` |
| **L3** | 重放 `answerDetails` | **仅交卷后** | `冗余恢复成功 · 重放/answerDetails` |
| **L4** | 读屏逐题累积 | 前面全挂，只翻过页 | `改用读屏累积的 N 道题` |

- L1/L2 命中后**不会**继续往下试；L3 默认关闭（设置→客户端→排障→重放兜底）
- 卷子与 `paper.json` 完全相同时只写一行 `卷源命中 · 60 题 · 与本地卷一致`，不重复落盘

## 4. 自检（不用考试也能跑）

```bash
cd ~/.zcode/workspace/*/sxz-solver-mac

node tools/papercheck.mjs            # L2 内存（零副作用）
node tools/papercheck.mjs --replay   # 附带 L3（只读 GET，交卷后才命中）
./build.sh --test                    # 对齐 45 + 队列 23
./tools/barktest-run                 # Bark 载荷/重试 15 条（需 /tmp/mockbark.py 在跑）
```

## 5. 常见问题

| 现象 | 先看 | 处理 |
|---|---|---|
| 手机上没系统通知 | 日志 `系统通知被级别拦截` / `系统通知已推送` | 设置→推送→系统通知切「全部」 |
| 只推答案、没整卷 | 日志有无 `卷源命中` | 无则靠 L2：点「解题」会自动补卷 |
| 推送「选项对不上，已拒答」 | 该题屏幕选项与卷面重合 <80% | 人工判断，别硬选 |
| 端口断 | 日志 `调试端口 9222 未开启` | 客户端挂了/没带端口启动 |
| 重启后没有整卷 | `~/Library/Application Support/SxzSolver/paper.json` 不存在 | 点「抓卷」或进答题页后点「解题」自动补 |
| 判断题答案重复 | `answers.json` 条数 > 唯一题数 | 有整卷时会自动归并（59 = 60 题里有一对同题） |

## 6. 数据位置

```
~/Library/Application Support/SxzSolver/
├── paper.json            整卷
├── answers.json          答案（键 = 题干+选项哈希，判断题按结论记）
└── logs/
    ├── engine-<date>.log     运行日志（2MB 轮转，30 天清理）
    ├── history.log           推送审计
    └── api-trace-<date>.jsonl 考试接口原始请求（含 Cookie，仅本机）
```

备份：`sxz-data-backup-*`、`sxz-paper-archive-*`（工作区根目录）

图标：`Resources/AppIcon.svg` → `./tools/makeicon.sh` 重新生成 icns（构建时自动打包）

## 7. 已知限制

- **L3 考试中不可用**：服务端对进行中的 examResultId 一律回「参数无效异常」，交卷后才返回 `subjectList`
- L2 依赖组件 data 属性名 `examininfo`；已做「任何带 subjectList 的对象」兜底，改版也大概率能活
- 单选题/多选题的屏幕类型只能按选项数猜，**有整卷时以卷面题型为准**显示
- 点停止会硬中断在飞的 LLM 请求，被中断的题不会补推
