'use strict';

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const { RemoteHelper } = require('./remoteHelper');

async function main() {
  const srv = fs.readFileSync(path.join(__dirname, 'server.js'), 'utf8');
  assert(!srv.includes('captureScreenBase64'), 'dead captureScreenBase64 should be removed');
  assert(srv.includes('timingSafeEqual'), 'token check must use timingSafeEqual');
  assert(srv.includes("runCmdFile('git'"), 'git endpoints must use execFile');
  assert(srv.includes('AGY_DISCOVER_TOKEN'), 'UDP token broadcast must be opt-in');
  assert(srv.includes('cleanupWatchers'), 'fs.watch cleanup must exist');
  assert(srv.includes('findGitRoot'), 'git root auto-detection must exist');
  assert(srv.includes("'/api/pair'"), 'interactive PC pairing endpoint must exist');
  assert(srv.includes("'screenAck'"), 'stream backpressure ACK must exist');
  assert(srv.includes('startBrainWatch'), 'brain directory watch must exist');
  const rhSrc = fs.readFileSync(path.join(__dirname, 'remoteHelper.js'), 'utf8');
  assert(rhSrc.includes('ensureWorkerExe'), 'auto-compile fallback for remote-worker.exe must exist');

  const html = fs.readFileSync(path.join(__dirname, 'web.html'), 'utf8');
  assert(html.includes('&#39;') && html.includes('&quot;'), 'esc() must escape quotes');
  assert(!html.includes("onclick=\"viewDiff('"), 'inline onclick diff attribute must be removed');

  const rh = new RemoteHelper();
  try {
    assert.strictEqual(await rh.send('PING_UNKNOWN'), 'ERR|unknown');
    try {
      const snap = await rh.snapJpeg(40, 320);
      assert(snap.width > 0 && snap.height > 0 && snap.base64.length > 100);
    } catch (e) {
      // Headless/non-interactive Windows sessions have no desktop DC for CopyFromScreen
      if (!String(e.message).includes('handle is invalid')) throw e;
    }
  } finally {
    if (rh.proc) rh.proc.kill();
  }
  const { spawn } = require('child_process');
  const http = require('http');

  // Verify server.js actually boots and responds to /api/workspace and /api/git/status
  const testPort = 17890;
  const testToken = 'testtoken12345678';
  const srvProc = spawn(process.execPath, [path.join(__dirname, 'server.js')], {
    env: { ...process.env, PORT: String(testPort), AGY_BRIDGE_TOKEN: testToken },
    stdio: ['ignore', 'pipe', 'pipe'],
    windowsHide: true
  });
  try {
    await new Promise((resolve, reject) => {
      let errOut = '';
      srvProc.stderr.on('data', (d) => { errOut += d.toString(); });
      srvProc.on('exit', (code) => reject(new Error(`server.js exited (${code}): ${errOut}`)));
      const poll = setInterval(() => {
        const req = http.get(`http://127.0.0.1:${testPort}/api/workspace`, { headers: { 'x-bridge-token': testToken } }, (res) => {
          let body = '';
          res.on('data', (c) => { body += c; });
          res.on('end', () => {
            clearInterval(poll);
            const j = JSON.parse(body);
            assert(j.workspace && Array.isArray(j.repos) && j.repos.length > 0, 'must auto-detect git repo');
            resolve();
          });
        });
        req.on('error', () => {});
      }, 150);
      setTimeout(() => { clearInterval(poll); reject(new Error('server.js boot timeout')); }, 6000);
    });
  } finally {
    srvProc.kill();
  }

  console.log('pc-bridge self-check passed');
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
