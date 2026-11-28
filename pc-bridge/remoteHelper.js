'use strict';

const { spawn, execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const WORKER_EXE = path.join(__dirname, 'remote-worker.exe');
const WORKER_CS = path.join(__dirname, 'RemoteWorker.cs');

function ensureWorkerExe() {
  if (fs.existsSync(WORKER_EXE)) return true;
  if (!fs.existsSync(WORKER_CS)) return false;
  const winDir = process.env.WINDIR || 'C:\\Windows';
  const csc = [
    path.join(winDir, 'Microsoft.NET', 'Framework64', 'v4.0.30319', 'csc.exe'),
    path.join(winDir, 'Microsoft.NET', 'Framework', 'v4.0.30319', 'csc.exe')
  ].find((p) => fs.existsSync(p));
  if (!csc) return false;
  execFileSync(csc, [
    '/nologo', '/optimize', `/out:${WORKER_EXE}`,
    '/r:System.Drawing.dll', '/r:System.Windows.Forms.dll', WORKER_CS
  ], { windowsHide: true });
  return fs.existsSync(WORKER_EXE);
}

/**
 * Persistent native .NET worker for low-latency JPEG screen capture and Win32 mouse/keyboard input.
 */
class RemoteHelper {
  constructor() {
    this.proc = null;
    this.queue = [];
    this.buffer = '';
    this.start();
  }

  start() {
    if (this.proc) return;
    if (!ensureWorkerExe()) {
      throw new Error('remote-worker.exe missing and .NET csc.exe compiler not found');
    }
    this.proc = spawn(WORKER_EXE, [], {
      windowsHide: true
    });
    this.proc.stdout.on('data', (chunk) => {
      this.buffer += chunk.toString();
      let idx;
      while ((idx = this.buffer.indexOf('\n')) !== -1) {
        const line = this.buffer.slice(0, idx).trim();
        this.buffer = this.buffer.slice(idx + 1);
        const item = this.queue.shift();
        if (item) {
          clearTimeout(item.timer);
          item.resolve(line);
        }
      }
    });
    this.proc.stderr.on('data', () => {});
    this.proc.on('error', (err) => {
      this._failAll(err);
    });
    this.proc.on('exit', () => {
      this._failAll(new Error('RemoteHelper exited'));
    });
  }

  _failAll(err) {
    this.proc = null;
    this.buffer = '';
    while (this.queue.length) {
      const item = this.queue.shift();
      clearTimeout(item.timer);
      item.reject(err);
    }
  }

  send(cmdLine) {
    if (!this.proc) this.start();
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        const idx = this.queue.findIndex((q) => q.resolve === resolve);
        if (idx !== -1) this.queue.splice(idx, 1);
        if (this.proc) this.proc.kill();
        reject(new Error('RemoteHelper command timed out'));
      }, 10_000);
      this.queue.push({ resolve, reject, timer });
      this.proc.stdin.write(cmdLine + '\n');
    });
  }

  async snapJpeg(quality = 55, maxWidth = 0) {
    const res = await this.send(`SNAP|${quality}|${maxWidth}`);
    const parts = res.split('|');
    if (parts[0] !== 'OK') throw new Error(parts[1] || 'Snap failed');
    return {
      width: Number(parts[1]),
      height: Number(parts[2]),
      left: Number(parts[3]),
      top: Number(parts[4]),
      base64: parts[5]
    };
  }

  async click(x, y) { return this.send(`CLICK|${Math.round(x)}|${Math.round(y)}`); }
  async dblClick(x, y) { return this.send(`DBLCLICK|${Math.round(x)}|${Math.round(y)}`); }
  async rightClick(x, y) { return this.send(`RCLICK|${Math.round(x)}|${Math.round(y)}`); }
  async move(x, y) { return this.send(`MOVE|${Math.round(x)}|${Math.round(y)}`); }
  async moveRel(dx, dy) { return this.send(`MOVEREL|${Math.round(dx)}|${Math.round(dy)}`); }
  async clickCur() { return this.send('CLICKCUR'); }
  async rightClickCur() { return this.send('RCLICKCUR'); }
  async scroll(delta) { return this.send(`SCROLL|${Math.round(delta)}`); }
  async sendText(text) {
    const b64 = Buffer.from(text, 'utf8').toString('base64');
    return this.send(`TEXT|${b64}`);
  }
  async sendKey(sendKeysExpr) { return this.send(`KEY|${sendKeysExpr}`); }
  async sendVk(mods, vk) {
    const modStr = Array.isArray(mods) ? mods.join(',') : '';
    return this.send(`VK|${modStr}|${vk || ''}`);
  }
}

module.exports = { RemoteHelper };
