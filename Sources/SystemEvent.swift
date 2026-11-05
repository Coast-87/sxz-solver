import Foundation

/// 系统事件 → 手机推送。
/// 分级：critical（必须立刻知道）/ important（正常关心）/ routine（可选噪音）
enum SystemEvent {
    // 生命周期
    case listening(port: Int)
    case portDown(port: Int)
    case pageConnected
    case pageLost
    // 卷面
    case paperCaptured(count: Int, source: String)
    case paperRecovered(count: Int, source: String)
    case paperMerged(count: Int, isNewVersion: Bool)
    case paperMissing
    case paperSuspicious(detail: String)
    // 解题
    case solveStart(count: Int, model: String)
    case solveDone(count: Int, high: Int, failed: [String])
    case solveCancelled(count: Int)
    case solveFailed(no: String, reason: String)
    // 风险
    case optionMismatch(no: String, matched: Int, total: Int)
    case llmFatal(reason: String)
    case leftExam

    /// 0 = 必须知道；1 = 值得知道；2 = 想知道才推
    var priority: Int {
        switch self {
        case .optionMismatch, .llmFatal, .paperMissing, .portDown, .paperSuspicious:
            return 0
        case .listening, .paperCaptured, .paperRecovered, .leftExam, .solveDone, .paperMerged:
            return 1
        case .pageConnected, .pageLost, .solveStart, .solveCancelled, .solveFailed:
            return 2
        }
    }

    var title: String {
        switch self {
        case .listening: return "开始监听"
        case .portDown: return "⚠️ 调试端口断了"
        case .pageConnected: return "已接入答题页"
        case .pageLost: return "答题页已断开"
        case .paperCaptured: return "整卷已捕获"
        case .paperRecovered: return "整卷已恢复"
        case .paperMerged: return "卷面已更新"
        case .paperMissing: return "⚠️ 没拿到整卷"
        case .paperSuspicious: return "⚠️ 卷面可疑"
        case .solveStart: return "开始解题"
        case .solveDone: return "解题完成"
        case .solveCancelled: return "解题已取消"
        case .solveFailed: return "单题解题失败"
        case .optionMismatch: return "⚠️ 选项对不上，已拒答"
        case .llmFatal: return "⚠️ LLM 鉴权/参数错误"
        case .leftExam: return "已离开答题页"
        }
    }

    var body: String {
        switch self {
        case .listening(let port):
            return "端口 \(port)，等待答题页"
        case .portDown(let port):
            return "端口 \(port) 不可访问 —— 客户端可能被关掉了，或没带 --remote-debugging-port 启动"
        case .pageConnected:
            return "已挂上 Network 监听，等整卷下发"
        case .pageLost:
            return "答题页 target 消失（交卷 / 刷新 / 退出）"
        case .paperCaptured(let c, let s):
            return "\(c) 题 · 来源 \(s)"
        case .paperRecovered(let c, let s):
            return "\(c) 题 · 从「\(s)」补回（网络没抓到，已用冗余通道）"
        case .paperMerged(let c, let v):
            return v ? "换卷：整卷替换 · \(c) 题" : "卷入新题 · 累计 \(c) 题"
        case .paperMissing:
            return "抓卷与三路冗余都没成功，只能逐题读屏作答"
        case .paperSuspicious(let d):
            return d
        case .solveStart(let n, let m):
            return "\(n) 题 · 并发 \(m)"
        case .solveDone(let n, let high, let failed):
            let f = failed.isEmpty ? "" : " · 失败 \(failed.count)（\(failed.prefix(6).joined(separator: ","))）"
            return "\(n) 题 · 高置信 \(high)\(f)"
        case .solveCancelled(let n):
            return "已中断，保留 \(n) 题"
        case .solveFailed(let no, let r):
            return "第 \(no) 题：\(String(r.prefix(80)))"
        case .optionMismatch(let no, let m, let t):
            return "第 \(no) 题 屏幕选项与卷面只对上 \(m)/\(t)，按铁律拒答，请人工核对"
        case .llmFatal(let r):
            return String(r.prefix(120))
        case .leftExam:
            return "已停止推题（交卷或退出考试）"
        }
    }

    /// 相同事件的去重键（只对非 critical 生效）
    var dedupKey: String {
        switch self {
        case .paperCaptured(let c, let s): return "paper-captured-\(c)-\(s)"
        case .paperRecovered(let c, let s): return "paper-recovered-\(c)-\(s)"
        case .paperMerged(let c, let v): return "paper-merged-\(c)-\(v)"
        case .solveDone(let n, _, let f): return "solve-done-\(n)-\(f.count)"
        default: return title
        }
    }
}
