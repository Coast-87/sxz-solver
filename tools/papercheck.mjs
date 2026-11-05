#!/usr/bin/env node
// papercheck —— 发卷冗余自检（只读）
//
// 直接对当前答题页跑 L2/L3 的探测器，输出来源判定，不改任何数据。
// 探测器 JS 从 Sources/Capture.swift 里现取，保证测的就是应用里跑的那份。
//
// 用法:
//   node tools/papercheck.mjs                 # 只测 L2（内存，零副作用）
//   node tools/papercheck.mjs --replay        # 附加测 L3（会发一次只读 GET）
//   node tools/papercheck.mjs --port 9333
//   node tools/papercheck.mjs --json          # 机器可读

import { readFileSync, existsSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..');

const args = process.argv.slice(2);
const port = Number((args.includes('--port') ? args[args.indexOf('--port') + 1] : '') || 9222);
const replay = args.includes('--replay');
const asJson = args.includes('--json');

const dataDir = join(homedir(), 'Library/Application Support/SxzSolver');

function extractJS(name) {
  const src = readFileSync(join(root, 'Sources/Capture.swift'), 'utf8');
  const m = src.match(new RegExp(`static let ${name} = #"""([\\s\\S]*?)"""#`));
  if (!m) throw new Error(`Sources/Capture.swift 里找不到 ${name}`);
  return m[1].trim();
}

async function targets() {
  const r = await fetch(`http://127.0.0.1:${port}/json`);
  return (await r.json()).filter(t => t.type === 'page' && t.webSocketDebuggerUrl);
}

async function openSession(url) {
  const ws = new WebSocket(url);
  let id = 0;
  const call = (method, params = {}) => new Promise((res, rej) => {
    const my = ++id;
    const h = e => {
      const d = JSON.parse(e.data);
      if (d.id === my) { ws.removeEventListener('message', h); d.error ? rej(new Error(d.error.message)) : res(d.result); }
    };
    ws.addEventListener('message', h);
    ws.send(JSON.stringify({ id: my, method, params }));
  });
  await new Promise((res, rej) => {
    ws.addEventListener('open', res, { once: true });
    ws.addEventListener('error', () => rej(new Error('WS 连接失败')), { once: true });
  });
  return { ws, call };
}

async function runExpr(sess, expr, awaitPromise = false) {
  const r = await sess.call('Runtime.evaluate', { expression: expr, returnByValue: true, awaitPromise });
  if (r.exceptionDetails) return { error: r.exceptionDetails.text || 'js exception' };
  try { return JSON.parse(r.result?.value || '{}'); } catch { return { error: '返回值不是 JSON' }; }
}

function fileState() {
  const f = p => {
    const full = join(dataDir, p);
    if (!existsSync(full)) return null;
    const st = statSync(full);
    let n = null;
    try { const j = JSON.parse(readFileSync(full, 'utf8')); n = Array.isArray(j) ? j.length : Object.keys(j).length; } catch {}
    return { exists: true, bytes: st.size, mtime: new Date(st.mtimeMs).toLocaleString('sv-SE').slice(0, 16), count: n };
  };
  return { paper: f('paper.json'), answers: f('answers.json') };
}

const report = { port, url: '', layers: {}, files: fileState() };
let failed = 0;

try {
  const list = await targets();
  const page = list.find(t => /examcontent|examanswer/i.test(t.url || '')) || list.find(t => (t.url || '').includes('talent'));
  if (!page) throw new Error('没找到答题页 target（先进考场，或确认客户端带 --remote-debugging-port 启动）');
  report.url = page.url;

  const sess = await openSession(page.webSocketDebuggerUrl);

  // L2：页面内存
  const mem = await runExpr(sess, extractJS('memoryProbeJS'));
  report.layers.L2 = mem.error
    ? { ok: false, detail: mem.error }
    : { ok: !!mem.ok, how: mem.how || null, count: mem.list ? mem.list.length : 0, why: mem.why || null };

  // L3：页面内重放（只读 GET）
  if (replay) {
    const rep = await runExpr(sess, extractJS('replayPaperJS'), true);
    report.layers.L3 = rep.error
      ? { ok: false, detail: rep.error }
      : { ok: !!rep.ok, count: rep.list ? rep.list.length : 0, why: rep.why || null, http: rep.status || null };
  }

  sess.ws.close();
} catch (e) {
  console.error('✗ ' + e.message);
  process.exit(1);
}

// L1：只能靠"监听是否挂上 + 有没有新响应"，见应用日志；这里给判定口径
const okL2 = report.layers.L2?.ok;

if (asJson) {
  console.log(JSON.stringify(report, null, 2));
  process.exit(okL2 ? 0 : 2);
}

const line = (label, good, text) => console.log(`${good ? '✓' : '✗'} ${label.padEnd(22)} ${text}`);

console.log('目标页 :', report.url.slice(0, 100));
console.log('数据   : paper.json', report.files.paper ? `${report.files.paper.count} 题 / ${report.files.paper.bytes}B / ${report.files.paper.mtime}` : '不存在',
            '| answers.json', report.files.answers ? `${report.files.answers.count} 条` : '不存在');
console.log('');

line('L2 页面内存', okL2, okL2
  ? `命中 ${report.layers.L2.count} 题（${report.layers.L2.how}）→ 整卷丢失时可靠它恢复`
  : `未命中：${report.layers.L2.why || '未知'}（考前页无卷面属正常）`);

if (replay) {
  const l3 = report.layers.L3;
  line('L3 页面内重放', l3.ok, l3.ok
    ? `命中 ${l3.count} 题（HTTP ${l3.http}）`
    : `未命中：${l3.why}`);
}

console.log('');
console.log('L1（响应监听）无法离线判定，看应用日志：');
console.log('   ✓ 卷源监听已挂上 ×N   → 已挂到 N 个页面');
console.log('   ✓ 卷源命中 · startExam · 60 题 → 抓到整卷');
console.log('   若只有「卷源监听已挂上」没有「卷源命中」，说明这局 startExam 早于监听发出（L2 会顶上）');

process.exit(okL2 || report.layers.L3?.ok ? 0 : 2);
