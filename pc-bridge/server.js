#!/usr/bin/env node
'use strict';

const http = require('http');
const dgram = require('dgram');
const fs = require('fs');
const path = require('path');
const os = require('os');
const crypto = require('crypto');
const { spawn, exec } = require('child_process');
const { URL } = require('url');
const QRCode = require('qrcode');
const { WebSocketServer, WebSocket } = require('ws');
const { RemoteHelper } = require('./remoteHelper');

const remote = new RemoteHelper();

const BRAIN_DIR = path.join(os.homedir(), '.gemini', 'antigravity', 'brain');
const AGENTAPI_BAT = path.join(os.homedir(), '.gemini', 'antigravity', 'bin', 'agentapi.bat');
const PORT = Number(process.env.PORT || 7890);
const TOKEN_FILE = path.join(__dirname, '.bridge-token');

let activeWorkspace = process.env.AGY_WORKSPACE || path.join(os.homedir(), '.gemini', 'antigravity', 'scratch');

function getOrCreateToken() {
  if (process.env.AGY_BRIDGE_TOKEN) return process.env.AGY_BRIDGE_TOKEN;
  try {
    const saved = fs.readFileSync(TOKEN_FILE, 'utf8').trim();
    if (saved) return saved;
  } catch {}
  const fresh = crypto.randomBytes(6).toString('hex');
  fs.writeFileSync(TOKEN_FILE, fresh, 'utf8');
  return fresh;
}
const TOKEN = getOrCreateToken();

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

function captureScreenBase64() {
  const tmpPng = path.join(os.tmpdir(), `agy-snap-${Date.now()}.png`);
  const ps = [
    "$ErrorActionPreference = 'Stop';",
    'Add-Type -AssemblyName System.Windows.Forms,System.Drawing;',
    '$b = [System.Windows.Forms.SystemInformation]::VirtualScreen;',
    '$bmp = New-Object System.Drawing.Bitmap($b.Width, $b.Height);',
    '$g = [System.Drawing.Graphics]::FromImage($bmp);',
    '$g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size);',
    `$bmp.Save('${tmpPng.replace(/'/g, "''")}', [System.Drawing.Imaging.ImageFormat]::Png);`,
    '$g.Dispose(); $bmp.Dispose();'
  ].join(' ');
  return new Promise((resolve, reject) => {
    exec(`powershell -NoProfile -Command "${ps}"`, { windowsHide: true, timeout: 15_000 }, async (err) => {
      try {
        if (err) return reject(err);
        const buf = await fs.promises.readFile(tmpPng);
        await fs.promises.unlink(tmpPng).catch(() => {});
        resolve(buf.toString('base64'));
      } catch (e) {
        reject(e);
      }
    });
  });
}

async function getGitChanges(cwd) {
  const statusRes = await runShell('git status --porcelain', cwd);
  if (!statusRes.ok && statusRes.output.includes('not a git repository')) {
    return { isRepo: false, files: [], totalAdded: 0, totalDeleted: 0 };
  }
  const numRes = await runShell('git diff --numstat', cwd);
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
    const status = line.slice(0, 2).trim();
    const file = line.slice(3).trim();
    const st = stats.get(file) || { added: 0, deleted: 0 };
    totalAdded += st.added;
    totalDeleted += st.deleted;
    files.push({ file, status, added: st.added, deleted: st.deleted });
  }
  return { isRepo: true, files, totalAdded, totalDeleted };
}

function readJson(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      try {
        const raw = Buffer.concat(chunks).toString('utf8');
        resolve(raw ? JSON.parse(raw) : {});
      } catch {
        reject(new Error('Invalid JSON'));
      }
    });
    req.on('error', reject);
  });
}

function sendJson(res, status, data) {
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(data));
}

// Track active file watchers per conversationId
const watchers = new Map();
const clients = new Map();

function ensureWatch(convId) {
  if (!convId || watchers.has(convId)) return;
  const tPath = getTranscriptPath(convId);
  if (!fs.existsSync(tPath)) return;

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

const server = http.createServer(async (req, res) => {
  const reqUrl = new URL(req.url || '/', 'http://localhost');
  const reqToken = req.headers['x-bridge-token'] || reqUrl.searchParams.get('token') || '';
  if (reqToken !== TOKEN) {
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
      const raw = await fs.promises.readFile(getTranscriptPath(id), 'utf8');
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
      sendJson(res, 200, { workspace: activeWorkspace });
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/workspace') {
      const body = await readJson(req);
      const dir = String(body.workspace || '').trim();
      if (!dir || !fs.existsSync(dir)) throw new Error('Directory not found');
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
      const cmd = file ? `git diff -- "${file.replace(/"/g, '')}"` : 'git diff';
      const r = await runShell(cmd, cwd);
      sendJson(res, 200, { diff: r.output || '(no diff)' });
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/git/discard') {
      const body = await readJson(req);
      const cwd = String(body.cwd || activeWorkspace);
      const file = String(body.file || '').trim();
      const cmd = file
        ? `git checkout -- "${file.replace(/"/g, '')}" 2>nul || git clean -fd -- "${file.replace(/"/g, '')}"`
        : 'git checkout -- . && git clean -fd';
      const r = await runShell(cmd, cwd);
      sendJson(res, 200, r);
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/git/pull') {
      const body = await readJson(req);
      const r = await runShell('git pull', String(body.cwd || activeWorkspace));
      sendJson(res, 200, r);
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/git/push') {
      const body = await readJson(req);
      const r = await runShell('git push', String(body.cwd || activeWorkspace));
      sendJson(res, 200, r);
      return;
    }

    if (req.method === 'POST' && reqUrl.pathname === '/api/git/commit') {
      const body = await readJson(req);
      const msg = String(body.message || 'Update from phone').replace(/"/g, '\\"');
      const r = await runShell(`git add -A && git commit -m "${msg}"`, String(body.cwd || activeWorkspace));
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
    res.writeHead(400, { 'Content-Type': 'text/plain' });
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

  const stopStream = () => {
    streaming = false;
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
      } else if (msg.type === 'startScreen') {
        stopStream();
        streaming = true;
        const fps = Math.min(20, Math.max(1, Number(msg.fps || 15)));
        const quality = Math.min(85, Math.max(25, Number(msg.quality || 40)));
        const maxWidth = Number(msg.maxWidth || 1280);
        screenTimer = setInterval(async () => {
          if (!streaming || busy || ws.readyState !== WebSocket.OPEN || ws.bufferedAmount > 512 * 1024) return;
          busy = true;
          try {
            const frame = await remote.snapJpeg(quality, maxWidth);
            if (ws.readyState === WebSocket.OPEN) {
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
  });
});

server.on('upgrade', (req, socket, head) => {
  const reqUrl = new URL(req.url || '/', 'http://localhost');
  if (reqUrl.searchParams.get('token') !== TOKEN) {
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
    const payload = JSON.stringify({
      name: os.hostname(),
      ip,
      port: PORT,
      token: TOKEN,
      url: `http://${ip}:${PORT}/?token=${TOKEN}`
    });
    udp.send(payload, rinfo.port, rinfo.address);
  }
});
udp.on('error', () => {});
udp.bind(7891, '0.0.0.0');
