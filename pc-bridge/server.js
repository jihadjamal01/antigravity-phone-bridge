#!/usr/bin/env node
'use strict';

const http = require('http');
const dgram = require('dgram');
const fs = require('fs');
const path = require('path');
const os = require('os');
const crypto = require('crypto');
const { spawn, exec, execFile } = require('child_process');
const { URL } = require('url');
const QRCode = require('qrcode');
const { WebSocketServer, WebSocket } = require('ws');
const { RemoteHelper } = require('./remoteHelper');

const remote = new RemoteHelper();

const BRAIN_DIR = path.join(os.homedir(), '.gemini', 'antigravity', 'brain');
const AGENTAPI_BAT = path.join(os.homedir(), '.gemini', 'antigravity', 'bin', 'agentapi.bat');
const PORT = Number(process.env.PORT || 7890);
const TOKEN_FILE = path.join(__dirname, '.bridge-token');
const MAX_BODY_BYTES = 25 * 1024 * 1024;

const GEMINI_DIR = path.join(os.homedir(), '.gemini').toLowerCase();

function findGitRoot(targetPath) {
  if (!targetPath) return '';
  let cur = path.resolve(String(targetPath));
  try {
    if (!fs.existsSync(cur)) return '';
    if (!fs.statSync(cur).isDirectory()) cur = path.dirname(cur);
  } catch {
    return '';
  }
  while (cur) {
    if (fs.existsSync(path.join(cur, '.git'))) return cur;
    const parent = path.dirname(cur);
    if (parent === cur) break;
    cur = parent;
  }
  return '';
}

function detectGitRepoFromTranscript(raw) {
  const lines = String(raw || '').split(/\r?\n/);
  for (let i = lines.length - 1; i >= 0; i--) {
    const line = lines[i].trim();
    if (!line) continue;
    try {
      const entry = JSON.parse(line);
      const calls = Array.isArray(entry.tool_calls) ? entry.tool_calls : [];
      for (let j = calls.length - 1; j >= 0; j--) {
        const args = calls[j]?.args || {};
        for (const key of ['Path', 'Cwd', 'TargetDir', 'Directory', 'Workspace']) {
          const val = cleanArgVal(args[key]);
          if (!val || val.toLowerCase().startsWith(GEMINI_DIR)) continue;
          const root = findGitRoot(val);
          if (root) return root;
        }
      }
    } catch {}
  }
  return '';
}

function listRecentGitWorkspaces(current = '') {
  const found = new Map();
  const addIfGit = (p) => {
    const root = findGitRoot(p);
    if (root) {
      const key = process.platform === 'win32' ? root.toLowerCase() : root;
      if (!found.has(key)) found.set(key, root);
    }
  };
  if (current) addIfGit(current);
  addIfGit(__dirname);
  try {
    const entries = fs.readdirSync(BRAIN_DIR, { withFileTypes: true })
      .filter((d) => d.isDirectory() && d.name !== 'tempmediaStorage')
      .map((d) => ({ p: getTranscriptPath(d.name) }))
      .filter((x) => fs.existsSync(x.p))
      .map((x) => ({ p: x.p, mtime: fs.statSync(x.p).mtimeMs }))
      .sort((a, b) => b.mtime - a.mtime)
      .slice(0, 10);
    for (const item of entries) {
      try {
        const root = detectGitRepoFromTranscript(fs.readFileSync(item.p, 'utf8'));
        if (root) addIfGit(root);
      } catch {}
    }
  } catch {}
  const devRoot = path.dirname(findGitRoot(__dirname) || 'C:\\Dev');
  try {
    if (fs.existsSync(devRoot)) {
      for (const d of fs.readdirSync(devRoot, { withFileTypes: true })) {
        if (d.isDirectory()) addIfGit(path.join(devRoot, d.name));
      }
    }
  } catch {}
  return Array.from(found.values());
}

let manualWorkspace = Boolean(process.env.AGY_WORKSPACE);
let activeWorkspace = process.env.AGY_WORKSPACE || listRecentGitWorkspaces()[0] || path.join(os.homedir(), '.gemini', 'antigravity', 'scratch');

function getOrCreateToken() {
  if (process.env.AGY_BRIDGE_TOKEN) return process.env.AGY_BRIDGE_TOKEN;
  try {
    const saved = fs.readFileSync(TOKEN_FILE, 'utf8').trim();
    if (saved) return saved;
  } catch {}
  const fresh = crypto.randomBytes(16).toString('hex');
  fs.writeFileSync(TOKEN_FILE, fresh, 'utf8');
  return fresh;
}
const TOKEN = getOrCreateToken();

function isValidToken(candidate) {
  const a = Buffer.from(String(candidate || ''), 'utf8');
  const b = Buffer.from(TOKEN, 'utf8');
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

function getPrimaryLanIp() {
  const ifaces = os.networkInterfaces();
  const candidates = [];
  for (const [name, addrs] of Object.entries(ifaces)) {
    if (!addrs) continue;
    const lower = name.toLowerCase();
    const isVirtual = /vethernet|wsl|docker|vmware|virtualbox|loopback/.test(lower);
    for (const addr of addrs) {
      if (addr.family !== 'IPv4' || addr.internal) continue;
      let score = isVirtual ? 0 : 10;
      if (addr.address.startsWith('192.168.')) score += 5;
      else if (addr.address.startsWith('10.')) score += 3;
      else if (addr.address.startsWith('172.')) score += 2;
      candidates.push({ address: addr.address, score });
    }
  }
  candidates.sort((a, b) => b.score - a.score);
  return candidates[0]?.address || '127.0.0.1';
}

function getTranscriptPath(convId) {
  return path.join(BRAIN_DIR, path.basename(convId), '.system_generated', 'logs', 'transcript.jsonl');
}

function extractUserText(raw) {
  if (!raw) return '';
  const m = raw.match(/<USER_REQUEST>\s*([\s\S]*?)\s*<\/USER_REQUEST>/);
  return (m ? m[1] : raw).trim();
}

function cleanArgVal(v) {
  if (v === undefined || v === null) return '';
  let s = String(v).trim();
  if (s.startsWith('"') && s.endsWith('"') && s.length >= 2) s = s.slice(1, -1);
  return s;
}

function summarizeToolCall(t) {
  const args = t.args || {};
  const summary = cleanArgVal(args.toolSummary);
  const pathVal = cleanArgVal(args.Path);
  const cmdVal = cleanArgVal(args.CommandLine);
  const actionVal = cleanArgVal(args.Action);
  const taskVal = cleanArgVal(args.TaskId);
  const detail = summary || pathVal || cmdVal || (actionVal ? `${actionVal} ${taskVal}`.trim() : '') || cleanArgVal(args.Prompt);
  const shortDetail = detail.length > 140 ? detail.slice(0, 140) + '...' : detail;
  return {
    name: t.name || 'tool',
    summary: shortDetail,
    command: cmdVal,
    path: pathVal
  };
}

function parseTranscriptLines(content) {
  const messages = [];
  let model = '';
  for (const line of content.split(/\r?\n/)) {
    if (!line.trim()) continue;
    try {
      const entry = JSON.parse(line);
      if (entry.model) model = entry.model;
      if (entry.type === 'USER_INPUT') {
        const text = extractUserText(entry.content);
        if (text) {
          messages.push({ id: entry.step_index, role: 'user', text, time: entry.created_at || '' });
        }
      } else if (entry.type === 'PLANNER_RESPONSE') {
        const text = (entry.response || entry.content || '').trim();
        const rawCalls = Array.isArray(entry.tool_calls) ? entry.tool_calls : [];
        const tools = rawCalls.map((t) => t.name);
        const toolDetails = rawCalls.map(summarizeToolCall);
        const fallbackText = toolDetails
          .map((td) => `- **${td.name}**${td.summary ? `: \`${td.summary}\`` : ''}`)
          .join('\n');
        if (text || tools.length) {
          messages.push({
            id: entry.step_index,
            role: 'assistant',
            text: text || fallbackText,
            tools,
            toolDetails,
            toolOutputs: [],
            time: entry.created_at || ''
          });
        }
      } else if (entry.type === 'GENERIC' && messages.length) {
        const last = messages[messages.length - 1];
        if (last.role === 'assistant' && entry.content) {
          const out = String(entry.content).trim();
          const cleaned = out.replace(/^(Created At|Completed At):.*\r?\n?/gm, '').trim();
          if (cleaned) {
            last.toolOutputs = last.toolOutputs || [];
            last.toolOutputs.push(cleaned.length > 800 ? cleaned.slice(0, 800) + '\n...' : cleaned);
          }
        }
      }
    } catch {}
  }
  return { messages, model };
}

async function listConversations() {
  if (!fs.existsSync(BRAIN_DIR)) return [];
  const entries = await fs.promises.readdir(BRAIN_DIR, { withFileTypes: true });
  const convs = [];
  for (const d of entries) {
    if (!d.isDirectory() || d.name === 'tempmediaStorage') continue;
    const tPath = getTranscriptPath(d.name);
    try {
      const stat = await fs.promises.stat(tPath);
      const raw = await fs.promises.readFile(tPath, 'utf8');
      const { messages: msgs, model } = parseTranscriptLines(raw);
      const firstUser = msgs.find((m) => m.role === 'user');
      convs.push({
        id: d.name,
        title: firstUser ? firstUser.text.slice(0, 60) : d.name,
        model,
        updatedAt: stat.mtimeMs,
        messageCount: msgs.length
      });
    } catch {}
  }
  convs.sort((a, b) => b.updatedAt - a.updatedAt);
  return convs;
}

const DAEMON_DIR = path.join(os.homedir(), '.gemini', 'antigravity', 'daemon');
const AGY_ENV_FILE = path.join(__dirname, '.agy-env.json');

function isPidAlive(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

function loadAgyEnv() {
  const env = { ...process.env };
  try {
    const saved = JSON.parse(fs.readFileSync(AGY_ENV_FILE, 'utf8'));
    for (const [k, v] of Object.entries(saved)) {
      if (!env[k] && v) env[k] = String(v);
    }
  } catch {}

  // Auto-detect live Antigravity hub_<port>.json (survives PC/Antigravity restarts)
  try {
    const files = fs.readdirSync(DAEMON_DIR)
      .filter((f) => /^hub_\d+\.json$/i.test(f))
      .map((f) => {
        const full = path.join(DAEMON_DIR, f);
        return { full, mtime: fs.statSync(full).mtimeMs };
      })
      .sort((a, b) => b.mtime - a.mtime);

    for (const f of files) {
      try {
        const hub = JSON.parse(fs.readFileSync(f.full, 'utf8'));
        if (hub.httpPort && hub.csrfToken && (!hub.pid || isPidAlive(hub.pid))) {
          env.ANTIGRAVITY_LS_ADDRESS = `localhost:${hub.httpPort}`;
          env.ANTIGRAVITY_CSRF_TOKEN = hub.csrfToken;
          if (hub.lsVersion) env.ANTIGRAVITY_LS_VERSION = `hub-${hub.lsVersion}`;
          env.ANTIGRAVITY_APP_DATA_DIR = path.join(os.homedir(), '.gemini', 'antigravity').replace(/\\/g, '/');
          break;
        }
      } catch {}
    }
  } catch {}

  return env;
}

function runAgentApi(args) {
  return new Promise((resolve, reject) => {
    const child = spawn('cmd.exe', ['/c', AGENTAPI_BAT, ...args], {
      windowsHide: true,
      env: loadAgyEnv()
    });
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', (d) => { stdout += d.toString(); });
    child.stderr.on('data', (d) => { stderr += d.toString(); });
    child.on('error', reject);
    child.on('close', (code) => {
      if (code === 0) resolve(stdout.trim());
      else reject(new Error(stderr.trim() || stdout.trim() || `agentapi exited with ${code}`));
    });
  });
}

function runShell(command, cwd = activeWorkspace) {
  return new Promise((resolve) => {
    exec(command, { cwd, timeout: 25_000, maxBuffer: 4 * 1024 * 1024 }, (err, stdout, stderr) => {
      resolve({
        ok: !err,
        code: err?.code ?? 0,
        output: [stdout, stderr, err && !stderr ? err.message : ''].filter(Boolean).join('\n').trim()
      });
    });
  });
}

function runCmdFile(bin, args, cwd = activeWorkspace) {
  return new Promise((resolve) => {
    execFile(bin, args, { cwd, timeout: 25_000, maxBuffer: 4 * 1024 * 1024, windowsHide: true }, (err, stdout, stderr) => {
      resolve({
        ok: !err,
        code: err?.code ?? 0,
        output: [stdout, stderr, err && !stderr ? err.message : ''].filter(Boolean).join('\n').trimEnd()
      });
    });
  });
}

async function getGitChanges(cwd) {
  const statusRes = await runCmdFile('git', ['status', '--porcelain'], cwd);
  if (!statusRes.ok && statusRes.output.includes('not a git repository')) {
    return { workspace: cwd, isRepo: false, files: [], totalAdded: 0, totalDeleted: 0 };
  }
  const numRes = await runCmdFile('git', ['diff', '--numstat'], cwd);
  const stats = new Map();
  for (const line of numRes.output.split(/\r?\n/)) {
    const parts = line.split('\t');
    if (parts.length === 3) {
      stats.set(parts[2], {
        added: Number(parts[0]) || 0,
        deleted: Number(parts[1]) || 0
      });
    }
  }
  const files = [];
  let totalAdded = 0;
  let totalDeleted = 0;
  for (const line of statusRes.output.split(/\r?\n/)) {
    if (!line.trim()) continue;
    const m = line.match(/^\s*([MADRCU?!]{1,2})\s+(.+)$/);
    if (!m) continue;
    const status = m[1];
    let file = m[2].trim();
    if (file.includes(' -> ')) file = file.split(' -> ').pop().trim();
    if (file.startsWith('"') && file.endsWith('"') && file.length >= 2) file = file.slice(1, -1);
    const st = stats.get(file) || { added: 0, deleted: 0 };
    totalAdded += st.added;
    totalDeleted += st.deleted;
    files.push({ file, status, added: st.added, deleted: st.deleted });
  }
  return { workspace: cwd, isRepo: true, files, totalAdded, totalDeleted };
}

function readJson(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    let settled = false;
    req.on('data', (c) => {
      if (settled) return;
      total += c.length;
      if (total > MAX_BODY_BYTES) {
        settled = true;
        req.destroy();
        reject(new Error('Payload too large'));
        return;
      }
      chunks.push(c);
    });
    req.on('end', () => {
      if (settled) return;
      settled = true;
      try {
        const raw = Buffer.concat(chunks).toString('utf8');
        resolve(raw ? JSON.parse(raw) : {});
      } catch {
        reject(new Error('Invalid JSON'));
      }
    });
    req.on('error', (err) => {
      if (!settled) {
        settled = true;
        reject(err);
      }
    });
  });
}

function sendJson(res, status, data) {
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(data));
}

// Track active file watchers per conversationId
const watchers = new Map();
const clients = new Map();

function ensureWatch(convId, retries = 10) {
  if (!convId || watchers.has(convId)) return;
  const tPath = getTranscriptPath(convId);
  if (!fs.existsSync(tPath)) {
    if (retries > 0) setTimeout(() => ensureWatch(convId, retries - 1), 300);
    return;
  }

  let timer;
  const watcher = fs.watch(tPath, () => {
    clearTimeout(timer);
    timer = setTimeout(async () => {
      try {
        const raw = await fs.promises.readFile(tPath, 'utf8');
        const { messages, model } = parseTranscriptLines(raw);
        const payload = JSON.stringify({ type: 'messages', conversationId: convId, messages, model });
        for (const [ws, watchedId] of clients.entries()) {
          if (watchedId === convId && ws.readyState === WebSocket.OPEN) {
            ws.send(payload);
          }
        }
      } catch {}
    }, 150);
  });
  watchers.set(convId, watcher);
}

let brainTimer = null;
function startBrainWatch() {
  if (!fs.existsSync(BRAIN_DIR)) return;
  fs.watch(BRAIN_DIR, () => {
    clearTimeout(brainTimer);
    brainTimer = setTimeout(async () => {
      try {
        const conversations = await listConversations();
        const payload = JSON.stringify({ type: 'conversations', conversations });
        for (const ws of clients.keys()) {
          if (ws.readyState === WebSocket.OPEN) ws.send(payload);
        }
      } catch {}
    }, 400);
  });
}
startBrainWatch();

function cleanupWatchers() {
  const active = new Set(clients.values());
  for (const [convId, watcher] of watchers.entries()) {
    if (!active.has(convId)) {
      watcher.close();
      watchers.delete(convId);
    }
  }
}

let pairPending = false;
function promptPcPairApproval(clientIp) {
  return new Promise((resolve) => {
    const safeIp = String(clientIp || '').replace(/[^0-9a-fA-F.:]/g, '');
    const ps = [
      'Add-Type -AssemblyName System.Windows.Forms;',
      `$r = [System.Windows.Forms.MessageBox]::Show("Allow Antigravity Bridge pairing from ${safeIp}?", "Antigravity Phone Bridge", [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question, [System.Windows.Forms.MessageBoxDefaultButton]::Button2, [System.Windows.Forms.MessageBoxOptions]::DefaultDesktopOnly);`,
      'if ($r -eq [System.Windows.Forms.DialogResult]::Yes) { exit 0 } else { exit 1 }'
    ].join(' ');
    execFile('powershell', ['-NoProfile', '-Command', ps], { timeout: 30_000, windowsHide: true }, (err) => {
      resolve(!err);
    });
  });
}

const server = http.createServer(async (req, res) => {
  const reqUrl = new URL(req.url || '/', 'http://localhost');
  if (req.method === 'POST' && reqUrl.pathname === '/api/pair') {
    if (pairPending) {
      sendJson(res, 429, { ok: false, error: 'Pairing prompt already open on PC' });
      return;
    }
    pairPending = true;
    try {
      const ip = (req.socket.remoteAddress || '').replace(/^::ffff:/, '');
      const ok = await promptPcPairApproval(ip);
      if (ok) sendJson(res, 200, { ok: true, token: TOKEN });
      else sendJson(res, 403, { ok: false, error: 'Pairing declined or timed out on PC' });
    } finally {
      pairPending = false;
    }
    return;
  }
  const reqToken = req.headers['x-bridge-token'] || reqUrl.searchParams.get('token') || '';
  if (!isValidToken(reqToken)) {
    res.writeHead(401, { 'Content-Type': 'text/plain' });
    res.end('Unauthorized');
    return;
  }

  try {
const AVAILABLE_MODELS = [
  { id: 'gemini-4-hydrogen-medium', label: 'Gemini 4 Hydrogen (Medium)' },
  { id: 'flash', label: 'Tier: Flash (Default)' },
  { id: 'flash_lite', label: 'Tier: Flash Lite (Fast)' },
  { id: 'pro', label: 'Tier: Pro (Complex)' }
];

    if (req.method === 'GET' && reqUrl.pathname === '/') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      res.end(fs.readFileSync(path.join(__dirname, 'web.html'), 'utf8'));
      return;
    }

    if (req.method === 'GET' && reqUrl.pathname === '/api/models') {
      sendJson(res, 200, { models: AVAILABLE_MODELS });
      return;
    }

    if (req.method === 'GET' && reqUrl.pathname === '/api/conversations') {
      sendJson(res, 200, { conversations: await listConversations() });
      return;
    }

    const convMatch = reqUrl.pathname.match(/^\/api\/conversations\/([^/]+)$/);
    if (req.method === 'GET' && convMatch) {
      const id = decodeURIComponent(convMatch[1]);
      const tPath = getTranscriptPath(id);
      if (!fs.existsSync(tPath)) {
        sendJson(res, 200, { conversationId: id, model: '', messages: [] });
        return;
      }
      const raw = await fs.promises.readFile(tPath, 'utf8');
      if (!manualWorkspace) {
        const detected = detectGitRepoFromTranscript(raw);
        if (detected) activeWorkspace = detected;
      }
      const { messages, model } = parseTranscriptLines(raw);
      sendJson(res, 200, { conversationId: id, model, messages });
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/conversations/new') {
      const body = await readJson(req);
      const prompt = String(body.prompt || '').trim();
      const model = String(body.model || 'flash').trim();
      if (!prompt) throw new Error('Prompt required');
      const out = await runAgentApi(['new-conversation', `--model=${model}`, prompt]);
      const match = out.match(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/i);
      sendJson(res, 200, { ok: true, output: out, conversationId: match ? match[0] : '' });
      return;
    }

    const sendMatch = reqUrl.pathname.match(/^\/api\/conversations\/([^/]+)\/send$/);
    if (req.method === 'POST' && sendMatch) {
      const id = decodeURIComponent(sendMatch[1]);
      const body = await readJson(req);
      const content = String(body.content || '').trim();
      if (!content) throw new Error('Message content required');
      const out = await runAgentApi(['send-message', id, content]);
      sendJson(res, 200, { ok: true, output: out });
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/upload') {
      const body = await readJson(req);
      const rawName = path.basename(String(body.filename || 'attachment.bin')).replace(/[^\w.\-() ]+/g, '_');
      const base64 = String(body.base64 || '');
      if (!base64) throw new Error('Empty file');
      const uploadDir = path.join(BRAIN_DIR, 'tempmediaStorage');
      await fs.promises.mkdir(uploadDir, { recursive: true });
      const dest = path.join(uploadDir, `${Date.now()}_${rawName}`);
      await fs.promises.writeFile(dest, Buffer.from(base64, 'base64'));
      sendJson(res, 200, { ok: true, path: dest, filename: rawName });
      return;
    }

    if (req.method === 'GET' && reqUrl.pathname === '/api/screenshot') {
      const q = Number(reqUrl.searchParams.get('q') || 60);
      const frame = await remote.snapJpeg(q);
      sendJson(res, 200, { ...frame, timestamp: Date.now() });
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/remote/input') {
      const body = await readJson(req);
      await handleRemoteInput(body);
      sendJson(res, 200, { ok: true });
      return;
    }

    if (req.method === 'GET' && reqUrl.pathname === '/api/workspace') {
      sendJson(res, 200, { workspace: activeWorkspace, repos: listRecentGitWorkspaces(activeWorkspace) });
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/workspace') {
      const body = await readJson(req);
      const dir = String(body.workspace || '').trim();
      if (!dir || !fs.existsSync(dir) || !fs.statSync(dir).isDirectory()) throw new Error('Directory not found');
      manualWorkspace = true;
      activeWorkspace = dir;
      sendJson(res, 200, { workspace: activeWorkspace });
      return;
    }

    if (req.method === 'GET' && reqUrl.pathname === '/api/git/status') {
      const cwd = reqUrl.searchParams.get('cwd') || activeWorkspace;
      sendJson(res, 200, await getGitChanges(cwd));
      return;
    }

    if (req.method === 'GET' && reqUrl.pathname === '/api/git/diff') {
      const cwd = reqUrl.searchParams.get('cwd') || activeWorkspace;
      const file = reqUrl.searchParams.get('file') || '';
      const args = file ? ['diff', '--', file] : ['diff'];
      const r = await runCmdFile('git', args, cwd);
      sendJson(res, 200, { diff: r.output || '(no diff)' });
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/git/discard') {
      const body = await readJson(req);
      const cwd = String(body.cwd || activeWorkspace);
      const file = String(body.file || '').trim();
      let r;
      if (file) {
        r = await runCmdFile('git', ['checkout', '--', file], cwd);
        if (!r.ok) r = await runCmdFile('git', ['clean', '-fd', '--', file], cwd);
      } else {
        r = await runCmdFile('git', ['checkout', '--', '.'], cwd);
        const c = await runCmdFile('git', ['clean', '-fd'], cwd);
        if (!r.ok || !c.ok) r = { ok: r.ok && c.ok, code: c.code || r.code, output: [r.output, c.output].filter(Boolean).join('\n') };
      }
      sendJson(res, 200, r);
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/git/pull') {
      const body = await readJson(req);
      const r = await runCmdFile('git', ['pull'], String(body.cwd || activeWorkspace));
      sendJson(res, 200, r);
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/git/push') {
      const body = await readJson(req);
      const r = await runCmdFile('git', ['push'], String(body.cwd || activeWorkspace));
      sendJson(res, 200, r);
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/git/commit') {
      const body = await readJson(req);
      const msg = String(body.message || 'Update from phone').trim() || 'Update from phone';
      const cwd = String(body.cwd || activeWorkspace);
      const addRes = await runCmdFile('git', ['add', '-A'], cwd);
      const r = addRes.ok ? await runCmdFile('git', ['commit', '-m', msg], cwd) : addRes;
      sendJson(res, 200, r);
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/exec') {
      const body = await readJson(req);
      const cmd = String(body.command || '').trim();
      if (!cmd) throw new Error('Empty command');
      const r = await runShell(cmd, String(body.cwd || activeWorkspace));
      sendJson(res, 200, r);
      return;
    }

    if (req.method === 'GET' && reqUrl.pathname === '/api/clipboard') {
      const r = await runShell('powershell -NoProfile -Command "Get-Clipboard"');
      sendJson(res, 200, { text: r.output });
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/clipboard') {
      const body = await readJson(req);
      const text = String(body.text || '');
      const b64 = Buffer.from(text, 'utf8').toString('base64');
      const ps = `[System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('${b64}')) | Set-Clipboard`;
      const r = await runShell(`powershell -NoProfile -Command "${ps}"`);
      sendJson(res, 200, r);
      return;
    }

    res.writeHead(404);
    res.end('Not found');
  } catch (err) {
    const status = err.message === 'Payload too large' ? 413 : 400;
    res.writeHead(status, { 'Content-Type': 'text/plain' });
    res.end(err.message || String(err));
  }
});

async function handleRemoteInput(msg) {
  const action = String(msg.action || '');
  const x = Number(msg.x || 0);
  const y = Number(msg.y || 0);
  if (action === 'click') return remote.click(x, y);
  if (action === 'dblclick') return remote.dblClick(x, y);
  if (action === 'rclick') return remote.rightClick(x, y);
  if (action === 'move') return remote.move(x, y);
  if (action === 'moverel') return remote.moveRel(x, y);
  if (action === 'clickcur') return remote.clickCur();
  if (action === 'rclickcur') return remote.rightClickCur();
  if (action === 'scroll') return remote.scroll(Number(msg.delta || 0));
  if (action === 'text') return remote.sendText(String(msg.text || ''));
  if (action === 'key') return remote.sendKey(String(msg.key || ''));
  if (action === 'vk') return remote.sendVk(msg.mods || [], String(msg.vk || ''));
}

const wss = new WebSocketServer({ noServer: true });
wss.on('connection', (ws) => {
  clients.set(ws, '');
  let screenTimer = null;
  let streaming = false;
  let busy = false;
  let waitingAck = false;
  let lastSentAt = 0;
  let lastJpeg = null;

  const stopStream = () => {
    streaming = false;
    waitingAck = false;
    lastJpeg = null;
    if (screenTimer) {
      clearInterval(screenTimer);
      screenTimer = null;
    }
  };

  ws.on('message', async (data) => {
    try {
      const msg = JSON.parse(data.toString());
      if (msg.type === 'watch' && msg.conversationId) {
        clients.set(ws, msg.conversationId);
        ensureWatch(msg.conversationId);
      } else if (msg.type === 'screenAck') {
        waitingAck = false;
      } else if (msg.type === 'startScreen') {
        stopStream();
        streaming = true;
        const fps = Math.min(20, Math.max(1, Number(msg.fps || 12)));
        const quality = Math.min(85, Math.max(15, Number(msg.quality || 30)));
        const maxWidth = Number(msg.maxWidth || 960);
        const useBinary = msg.binary === true;
        const useAck = msg.ack === true;
        screenTimer = setInterval(async () => {
          if (!streaming || busy || ws.readyState !== WebSocket.OPEN) return;
          if (useAck && waitingAck && Date.now() - lastSentAt < 1500) return;
          if (ws.bufferedAmount > 64 * 1024) return;
          busy = true;
          try {
            const frame = await remote.snapJpeg(quality, maxWidth);
            if (ws.readyState !== WebSocket.OPEN) return;
            const jpeg = Buffer.from(frame.base64, 'base64');
            const now = Date.now();
            if (lastJpeg && Buffer.compare(jpeg, lastJpeg) === 0 && now - lastSentAt < 2500) return;
            lastJpeg = jpeg;
            lastSentAt = now;
            if (useAck) waitingAck = true;
            if (useBinary) {
              const pkt = Buffer.allocUnsafe(16 + jpeg.length);
              pkt.writeInt32LE(frame.width | 0, 0);
              pkt.writeInt32LE(frame.height | 0, 4);
              pkt.writeInt32LE(frame.left | 0, 8);
              pkt.writeInt32LE(frame.top | 0, 12);
              jpeg.copy(pkt, 16);
              ws.send(pkt, { binary: true });
            } else {
              ws.send(JSON.stringify({ type: 'screenFrame', ...frame }));
            }
          } catch {} finally {
            busy = false;
          }
        }, Math.round(1000 / fps));
      } else if (msg.type === 'stopScreen') {
        stopStream();
      } else if (msg.type === 'remoteInput') {
        await handleRemoteInput(msg);
      }
    } catch {}
  });
  ws.on('close', () => {
    stopStream();
    clients.delete(ws);
    cleanupWatchers();
  });
});

server.on('upgrade', (req, socket, head) => {
  const reqUrl = new URL(req.url || '/', 'http://localhost');
  if (!isValidToken(reqUrl.searchParams.get('token'))) {
    socket.write('HTTP/1.1 401 Unauthorized\r\n\r\n');
    socket.destroy();
    return;
  }
  wss.handleUpgrade(req, socket, head, (ws) => wss.emit('connection', ws, req));
});

server.listen(PORT, '0.0.0.0', async () => {
  const ip = getPrimaryLanIp();
  const url = `http://${ip}:${PORT}/?token=${TOKEN}`;
  const qr = await QRCode.toString(url, { type: 'terminal', small: true });
  console.log('\nAntigravity CLI Phone Bridge');
  console.log('URL:', url);
  console.log(qr);
});

const udp = dgram.createSocket('udp4');
udp.on('message', (msg, rinfo) => {
  if (msg.toString().trim() === 'AGY_DISCOVER') {
    const ip = getPrimaryLanIp();
    const payloadObj = {
      name: os.hostname(),
      ip,
      port: PORT,
      requiresToken: true
    };
    if (process.env.AGY_DISCOVER_TOKEN === '1') {
      payloadObj.token = TOKEN;
      payloadObj.url = `http://${ip}:${PORT}/?token=${TOKEN}`;
    }
    udp.send(JSON.stringify(payloadObj), rinfo.port, rinfo.address);
  }
});
udp.on('error', () => {});
udp.bind(7891, '0.0.0.0');
