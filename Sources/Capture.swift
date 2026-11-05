import Foundation

/// 抓取层：与客户端 CDP 通信，产出「整卷」或「当前题」
final class Capture {
    private let port: Int

    init(port: Int) { self.port = port }

    var cdpBase: String { "http://127.0.0.1:\(port)" }

    // MARK: - 连接

    func isPortOpen() async -> Bool {
        await CDPClient.isPortOpen(port: port)
    }

    /// 找到答题页 target（examContent / examAnswer）
    func findExamTarget() async -> CDPClient.Target? {
        guard let list = try? await CDPClient.listTargets(port: port) else { return nil }
        return list.first { t in
            let u = t.url.lowercased()
            return u.contains("/examcontent") || u.contains("/examanswer")
        }
    }

    func connect(to target: CDPClient.Target) async throws -> CDPClient {
        guard let ws = target.webSocketDebuggerUrl else { throw CaptureError.noWebSocket }
        let client = CDPClient()
        try await client.connect(wsURL: ws)
        _ = try? await client.send("Runtime.enable")
        return client
    }

    // MARK: - 读当前题

    func readCurrentQuestion(_ client: CDPClient) async throws -> ScreenQuestion? {
        let text = try await client.evaluate(Parser.extractPageTextJS)
        guard !text.isEmpty else { return nil }
        return Parser.parseScreenQuestion(text)
    }

    // MARK: - L2 冗余：页面内存里的整卷

    /// 考试页把整卷挂在组件 data 的 `examininfo.subjectList` 上，
    /// 点过「开始答题」后立刻可读，**不依赖任何网络请求**。
    /// 实测本客户端（2026-11-05）可用的路径：
    ///   ① `#app._vnode.component` 的组件树（Vue3 生产构建，47 个实例可达）
    ///   ② 元素上的 `__vue__` / `__vueParentComponent` 实例链
    ///   ③ `#app.__vue_app__._instance`（部分构建才有）
    static let memoryProbeJS = #"""
    (() => {
      const out = { ok: false, why: 'unknown' };
      const unwrap = (v) => (v && v.__v_isRef ? v.value : v);
      const isList = (v) => { v = unwrap(v); return v && Array.isArray(v.subjectList) && v.subjectList.length >= 3; };
      // 已知名字：examinfo / examinfo 两种拼写都试（本客户端实测是 examinfo）
      const scanNamed = (o) => {
        if (!o || typeof o !== 'object') return null;
        for (const key of ['examinfo', 'examininfo', 'examInfo', 'examData', 'paperInfo']) {
          const v = unwrap(o[key]);
          if (isList(v)) return unwrap(v).subjectList;
        }
        return null;
      };
      // 名字未知时兜底：data 里任何带 subjectList 的对象（读屏改版也能活）
      const scanAny = (o) => {
        if (!o || typeof o !== 'object') return null;
        let keys = [];
        try { keys = Object.keys(o); } catch (e) { return null; }
        for (const k of keys) {
          let v; try { v = unwrap(o[k]); } catch (e) { continue; }
          if (isList(v)) return unwrap(v).subjectList;
        }
        return null;
      };
      const hit = (src) => {
        const l = scanNamed(src);
        if (l) { out.ok = true; out.list = l; return true; }
        return false;
      };
      // 组件实例的四个可能位置都看：Options API 的 data、setupState、渲染 ctx、proxy
      const hitInst = (inst) => {
        if (!inst) return false;
        for (const src of [inst.data, inst.setupState]) {
          const l = scanNamed(src) || scanAny(src);
          if (l) { out.ok = true; out.list = l; return true; }
        }
        for (const src of [inst.ctx, inst.proxy]) {
          if (hit(src)) return true;
        }
        return false;
      };
      const walkTree = (rootInst, how) => {
        if (!rootInst) return false;
        const stack = [rootInst];
        let n = 0;
        while (stack.length && n++ < 8000) {
          const inst = stack.pop();
          if (hitInst(inst)) { out.how = how; return true; }
          const walk = (vn) => {
            if (!vn || typeof vn !== 'object') return;
            if (vn.component) stack.push(vn.component);
            if (vn.suspense && vn.suspense.activeBranch) walk(vn.suspense.activeBranch);
            if (vn.ssContent) walk(vn.ssContent);
            if (Array.isArray(vn.children)) for (const c of vn.children) walk(c);
          };
          walk(inst.subTree);
        }
        return false;
      };
      const els = document.querySelectorAll('*');
      const rootEl = document.querySelector('#app');
      // ① 组件树（最快，优先）
      if (rootEl && rootEl._vnode && rootEl._vnode.component && walkTree(rootEl._vnode.component, 'vnode-root')) {
        return JSON.stringify(out);
      }
      // ② 元素实例链
      for (let i = 0; i < els.length && i < 8000; i++) {
        const roots = [els[i].__vueParentComponent, els[i].__vue__];
        for (const r of roots) {
          let cur = r, d = 0;
          while (cur && d++ < 90) {
            if (hitInst(cur) || hit(cur)) { out.how = 'el-instance'; return JSON.stringify(out); }
            cur = cur.parent || cur.$parent;
          }
        }
      }
      // ③ __vue_app__
      const app = rootEl && (rootEl.__vue_app__ || rootEl.__vueApp);
      if (app && app._instance && walkTree(app._instance, 'app-tree')) return JSON.stringify(out);
      out.why = 'no-component-with-examinfo';
      out.els = els.length;
      out.hasRoot = !!(rootEl && rootEl._vnode && rootEl._vnode.component);
      return JSON.stringify(out);
    })()
    """#


    /// L3 冗余：页面内重放只读接口（answerDetails）。用页面自己的 cookie，不新建会话。
    /// 刻意不碰 startExam —— 那会新增考试记录。
    static let replayPaperJS = #"""
    (async () => {
      const out = { ok: false, why: '' };
      const grab = (o) => {
        if (!o) return '';
        const v = o.examininfo || o.examinInfo || (o.$data && o.examininfo);
        return v && v.examResultId ? String(v.examResultId) : '';
      };
      const walkTree = (rootInst) => {
        if (!rootInst) return '';
        const stack = [rootInst];
        let n = 0;
        while (stack.length && n++ < 8000) {
          const inst = stack.pop();
          const r = grab(inst.ctx || inst.proxy || inst);
          if (r) return r;
          const walk = (vn) => {
            if (!vn || typeof vn !== 'object') return;
            if (vn.component) stack.push(vn.component);
            if (vn.suspense && vn.suspense.activeBranch) walk(vn.suspense.activeBranch);
            if (vn.ssContent) walk(vn.ssContent);
            if (Array.isArray(vn.children)) for (const c of vn.children) walk(c);
          };
          walk(inst.subTree);
        }
        return '';
      };
      const findRid = () => {
        const rootEl = document.querySelector('#app');
        let r = (rootEl && rootEl._vnode && rootEl._vnode.component) ? walkTree(rootEl._vnode.component) : '';
        if (r) return r;
        const els = document.querySelectorAll('*');
        for (let i = 0; i < els.length && i < 8000; i++) {
          for (const root of [els[i].__vueParentComponent, els[i].__vue__]) {
            let cur = root, d = 0;
            while (cur && d++ < 90) {
              const hit = grab(cur.ctx || cur.proxy || cur);
              if (hit) return hit;
              cur = cur.parent || cur.$parent;
            }
          }
        }
        for (let i = 0; i < localStorage.length; i++) {
          const k = localStorage.key(i) || '';
          if (k.indexOf('examResultId_') === 0) return k.split('_')[1];
        }
        const m = location.href.match(/examResultId=(\d+)/);
        return m ? m[1] : '';
      };
      const rid = findRid();
      if (!rid) { out.why = 'no-examResultId'; return JSON.stringify(out); }

      // 真实接口要求的身份头（2026-11-05 从 api-trace 实测得出）
      const cookie = (name) => {
        for (const c of (document.cookie || '').split(';')) {
          const i = c.indexOf('=');
          if (i > 0 && c.slice(0, i).trim() === name) return c.slice(i + 1).trim();
        }
        return '';
      };
      let uid = cookie('user_id') || '';
      if (!uid) {
        for (let i = 0; i < localStorage.length; i++) {
          const k = localStorage.key(i) || '';
          if (k.indexOf('accountsInfo_') === 0) { uid = k.split('_')[1] || ''; break; }
        }
      }
      const tenant = (location.pathname.split('/')[2] || '');
      const headers = {
        'Accept': 'application/json, text/plain, */*',
        'Authorization': 'Bearer ' + cookie('access_token'),
        'uuid': localStorage.getItem('uuid') || '',
        'user_id': uid,
        'tenantId': tenant,
        'tenant_id': tenant,
        'sxz-lang': localStorage.getItem('sxz-lang') || 'zh_CN',
      };
      const url = location.origin + '/api/iexam/api/iexam/useranswer/v1/examResults/answerDetails/' + rid
                + (tenant ? '?tenant_id=' + tenant : '');
      try {
        const r = await fetch(url, { credentials: 'include', headers: headers });
        let j = null;
        try { j = await r.json(); } catch (e) {}
        const d = (j && j.data) || {};
        const list = d.subjectList || (d.data && d.data.subjectList) || null;
        if (list && list.length) { out.ok = true; out.list = list; out.status = r.status; out.rid = rid; return JSON.stringify(out); }
        out.why = 'no-subjectList:http' + r.status + ':code' + (j && j.code) + ':' + ((j && j.message) || '');
      } catch (e) {
        out.why = 'fetch-failed:' + (e && e.message);
      }
      return JSON.stringify(out);
    })()
    """#

    struct Probe {
        var paper: [PaperQuestion]
        var detail: String
        var ok: Bool { !paper.isEmpty }
    }

    /// 从页面内存取整卷
    func readPaperFromMemory(_ client: CDPClient) async -> Probe {
        do {
            let raw = try await client.evaluate(Self.memoryProbeJS)
            return Self.parseProbe(raw, channel: "内存")
        } catch {
            return Probe(paper: [], detail: "内存探测异常：\(error.localizedDescription)")
        }
    }

    /// 页面内重放 answerDetails 取整卷
    func readPaperByReplay(_ client: CDPClient) async -> Probe {
        do {
            let raw = try await client.evaluateAwaiting(Self.replayPaperJS, timeout: 20)
            return Self.parseProbe(raw, channel: "重放")
        } catch {
            return Probe(paper: [], detail: "重放异常：\(error.localizedDescription)")
        }
    }

    private static func parseProbe(_ raw: String, channel: String) -> Probe {
        guard !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return Probe(paper: [], detail: "\(channel)：页面无返回")
        }
        let why = (obj["why"] as? String) ?? ""
        guard (obj["ok"] as? Bool) == true,
              let list = obj["list"] as? [[String: Any]] else {
            return Probe(paper: [], detail: "\(channel)：\(why.isEmpty ? "未命中" : why)")
        }
        let paper = Parser.normalizePaper(list)
        let how = (obj["how"] as? String) ?? channel
        return Probe(paper: paper, detail: "\(channel)/\(how) · \(paper.count) 题")
    }

    // MARK: - 抓整卷

    /// 监听任意携带 subjectList 的响应（startExam / switchPaper / 将来改名）
    /// 必须在「开始答题」之前调用
    func grabPaper(_ client: CDPClient, timeout: TimeInterval = 1800,
                   onLog: @escaping (String, LogLine.Level) -> Void) async throws -> [PaperQuestion] {
        try await client.send("Network.enable", [
            "maxTotalBufferSize": 300 * 1024 * 1024,
            "maxPostDataSize": 5 * 1024 * 1024,
        ])

        return try await withCheckedThrowingContinuation { cont in
            let box = ResultBox()
            let lock = NSLock()

            client.onEvent = { method, params in
                guard !box.done else { return }
                switch method {
                case "Network.responseReceived":
                    // 只排除静态资源，其余 JSON 响应一律待检（不再按 URL 白名单）
                    guard let resp = params["response"] as? [String: Any],
                          let url = resp["url"] as? String,
                          let reqId = params["requestId"] as? String,
                          !url.contains(".js"), !url.contains(".css"), !url.contains(".png") else { return }
                    lock.lock(); box.pending[reqId] = url; lock.unlock()

                case "Network.loadingFinished":
                    guard let reqId = params["requestId"] as? String else { return }
                    lock.lock()
                    let url = box.pending.removeValue(forKey: reqId)
                    lock.unlock()
                    guard url != nil else { return }

                    Task {
                        do {
                            let r = try await client.send("Network.getResponseBody", ["requestId": reqId])
                            guard var body = r["body"] as? String, !body.isEmpty else { return }
                            // CDP 可能返回 base64 体（大响应/二进制）
                            if (r["base64Encoded"] as? Bool) == true {
                                guard let d = Data(base64Encoded: body),
                                      let text = String(data: d, encoding: .utf8) else { return }
                                body = text
                            }
                            guard body.contains("subjectList") else { return }
                            let json = try JSONSerialization.jsonObject(with: Data(body.utf8))
                            guard let list = Parser.findSubjectList(json), list.count >= 10 else { return }
                            let paper = Parser.normalizePaper(list)
                            lock.lock()
                            guard !box.done else { lock.unlock(); return }
                            box.done = true
                            lock.unlock()
                            let src = (url ?? "").split(separator: "/").suffix(2).joined(separator: "/")
                            onLog("已捕获整卷 · \(paper.count) 题（来源 \(src)）", .ok)
                            cont.resume(returning: paper)
                        } catch {
                            onLog("解析整卷失败：\(error.localizedDescription)", .warn)
                        }
                    }

                default: break
                }
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                lock.lock()
                guard !box.done else { lock.unlock(); return }
                box.done = true
                lock.unlock()
                cont.resume(throwing: CaptureError.grabTimeout)
            }
        }
    }
}

private final class ResultBox: @unchecked Sendable {
    var done = false
    var pending: [String: String] = [:]
}

enum CaptureError: LocalizedError {
    case noWebSocket
    case grabTimeout

    var errorDescription: String? {
        switch self {
        case .noWebSocket: return "答题页没有可用的调试 WebSocket"
        case .grabTimeout: return "等待 startExam 超时（是否已在「开始答题」之前挂上？）"
        }
    }
}
