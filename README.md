# Antigravity Phone Bridge

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform: Windows](https://img.shields.io/badge/PC-Windows%2010%2F11-0078D6.svg)](#pc-setup-windows)
[![Platform: Android](https://img.shields.io/badge/Mobile-Android%20APK-3DDC84.svg)](#android-app-setup)
[![Platform: iOS](https://img.shields.io/badge/Mobile-iOS%20Safari%20Web-000000.svg)](#ios--iphone--ipad-setup)
[![Node.js](https://img.shields.io/badge/Node.js-18%2B-339933.svg)](https://nodejs.org/)
[![Flutter](https://img.shields.io/badge/Flutter-3.x-02569B.svg)](https://flutter.dev/)

Control **Antigravity CLI**, **Git**, **PC Terminal**, **Clipboard**, and your **Windows Desktop** directly from your **Android** or **iPhone / iPad (iOS Safari)** over your local Wi-Fi network—with zero cloud relay.

---

## Download & Quick Start (No Build Required)

### 1. PC Setup (Windows)
1. Go to [**Releases → Latest**](https://github.com/jihadjamal01/antigravity-phone-bridge/releases/latest) and download **`antigravity-phone-bridge-pc.zip`** (requires [Node.js 18+](https://nodejs.org/) and Antigravity).
2. Extract and double-click **`install.bat`** (only needed once).

### 2. Connect Your Phone (Same Wi-Fi)
- **Android:** Download and install **`antigravity-bridge.apk`** from [**Releases → Latest**](https://github.com/jihadjamal01/antigravity-phone-bridge/releases/latest), then open it—it auto-discovers your PC.
- **iPhone / iPad (iOS):** No app install needed! Scan the QR code printed by the PC bridge (or open `http://<PC_LAN_IP>:7890/?token=<TOKEN>` in **Safari**). Tap **Share → Add to Home Screen** to use it like a native app.

---

## Features

### 1. Antigravity CLI Chat
- **Live WebSocket Streaming:** Watches Antigravity's local `transcript.jsonl` and streams responses in real time.
- **PC-Style Markdown Rendering:** Headings, bullet/numbered lists, inline code pills, link labels, and dark monospace code blocks with a one-tap **Copy** button.
- **Session & Model Management:** Switch between conversations, start `+ New` chats, pick AI models (`gemini-4-hydrogen-medium`, `flash`, `flash_lite`, `pro`), and tap **Review** on file-editing messages to inspect diffs.
- **Attachments:** Attach images, PDFs, or files from your phone (`📎`)—uploaded over LAN to `tempmediaStorage` and linked into the chat message.

### 2. Git Workspace Manager
- **Auto Git Repo Detection:** Automatically detects the active Git repository from your recent Antigravity conversations (and lists detected repos under **Change**).
- View changed file counts and total `+added` / `-deleted` line stats.
- Tap any file for a syntax-colored unified diff.
- One-tap **Pull**, **Commit**, **Push**, and **Discard/Remove** (single file or all changes).

### 3. AnyDesk-Style Remote PC Screen
- **Low-Latency Binary Stream:** Native `.NET` worker (`RemoteWorker.cs`) captures `VirtualScreen` including the real Windows hardware mouse cursor (`GetCursorInfo` + `DrawIcon`) over binary WebSocket frames with 1-frame ACK backpressure and duplicate-frame skipping.
- **Eco / HD Presets:** Defaults to **Eco** (`854px`, `q=26`, `10 FPS`) for smooth cellular/VPN control, with a 1-tap toggle to **HD** (`1280px`, `q=45`, `15 FPS`) on fast Wi-Fi.
- **Fullscreen Mode:** Collapsible floating top-right pill (`Live`, `Mode`, `Eco/HD`, `Cursor Settings`, `Keyboard`, `Exit Fullscreen`).
- **3 Control Modes:**
  - **Touch:** Tap to left-click, double-tap to double-click, long-press to right-click, vertical drag to scroll.
  - **Cursor (Trackpad):** Smooth relative cursor movement with a **Gear (`⚙️`)** panel (`0.5x–6.0x` sensitivity slider, precision nudge D-pad, `L-Click`, `R-Click`).
  - **Zoom:** Pinch-to-zoom and pan.
- **Full Laptop Keyboard:** Sticky modifier toggles (`Ctrl`, `Win`, `Alt`, `Shift`), `Esc`, `F1`–`F12`, `PrtSc`, `Del`, `QWERTY`, Arrow keys, `WinKey`, and quick text input.

### 4. PC Tools & Zero-Config LAN Pairing
- **PC Terminal:** Run shell commands on the PC workspace with quick chips (`git status`, `node -v`, `dir`).
- **Clipboard Sync:** Pull text from or push text to the Windows clipboard.
- **UDP Auto-Discovery (`7891`) & 1-Tap PC Pairing:** Automatically finds your PC on the same Wi-Fi without broadcasting the secret token; tap **Pair with PC** and click **Yes** on the Windows confirmation popup (or use **Paste URL** / manual IP, Port, and Token).
- **Use Outside Home Wi-Fi (Tailscale):** Install [Tailscale](https://tailscale.com/download) on PC and phone, then connect to your PC's `100.x.y.z` Tailscale IP (`http://<TAILSCALE_IP>:7890/?token=<TOKEN>`).
- **Auto-Reconnect Across Restarts:** Registers an `ONLOGON` Windows Scheduled Task and auto-detects live Antigravity `hub_<port>.json` daemons.

---

## Repository Structure

```text
antigravity-phone-bridge/
├── pc-bridge/
│   ├── server.js           # LAN HTTP + WebSocket + UDP discovery server
│   ├── web.html            # Mobile Web / iOS Safari PWA client
│   ├── remoteHelper.js     # Persistent IPC wrapper for remote-worker.exe
│   ├── RemoteWorker.cs     # Native .NET GDI+ screen capture & Win32 input worker
│   ├── start-bridge.vbs    # Silent Windows background launcher
│   ├── install.bat         # 1-click Windows setup & logon task installer
│   └── package.json
├── mobile-apk/
│   ├── lib/main.dart       # Flutter Material 3 Android app
│   └── android/            # Native AndroidManifest & MethodChannel file picker
├── .gitignore
├── LICENSE                 # MIT License
└── README.md
```

---

## PC Setup (Windows)

### Prerequisites
- **Windows 10 / 11**
- **Node.js 18+**
- **Antigravity** installed and running on the PC

### 1-Click Install
1. Clone the repository:
   ```powershell
   git clone https://github.com/jihadjamal01/antigravity-phone-bridge.git
   cd antigravity-phone-bridge\pc-bridge
   ```
2. Compile the native remote worker (uses built-in Windows .NET Framework):
   ```powershell
   C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /optimize /out:remote-worker.exe /r:System.Drawing.dll /r:System.Windows.Forms.dll RemoteWorker.cs
   ```
3. Run `install.bat` (installs npm packages, registers the `AntigravityPhoneBridge` logon task, and starts the server).

### Manual Run
```powershell
cd pc-bridge
npm install
node server.js
```
A terminal QR code and LAN URL (`http://<LAN_IP>:7890/?token=<TOKEN>`) will be printed.

---

### iOS / iPhone / iPad Setup
iOS users do not need to install an APK or build anything:
1. Start the PC bridge (`agy-phone` or `install.bat`) — it prints a QR code and LAN URL.
2. On your iPhone/iPad (same Wi-Fi), scan the QR code or open `http://<PC_LAN_IP>:7890/?token=<TOKEN>` in **Safari**.
3. Tap **Share → Add to Home Screen** for a full-screen app experience with Chat, Attachments, Git, Remote PC Screen, and Tools.

### Android App Setup

### Build APK from Source
Requires **Flutter SDK** and **Android SDK**:
```powershell
cd mobile-apk
flutter pub get
flutter build apk --release
```
Output APK: `mobile-apk/build/app/outputs/flutter-apk/app-release.apk`

### Connect Phone to PC
1. Connect your Android phone and Windows PC to the **same Wi-Fi network** (or both on **Tailscale** for remote access).
2. Open **Antigravity Bridge** on your phone — it discovers your PC via UDP port `7891` (or enter your PC's Tailscale `100.x.y.z` IP).
3. Tap **Pair with PC** and click **Yes** on the Windows approval popup (or tap **Paste URL** / enter the token from `pc-bridge/.bridge-token`). It stays saved for future sessions.

---

## HTTP & WebSocket API

All requests (except `POST /api/pair`) require `?token=<TOKEN>` or header `x-bridge-token: <TOKEN>`.

| Endpoint | Method | Description |
| :--- | :--- | :--- |
| `/api/pair` | `POST` | Request pairing token (shows Windows Yes/No approval prompt on PC) |
| `/api/workspace` | `GET` / `POST` | Get active workspace + detected Git repos, or set workspace |
| `/api/conversations` | `GET` | List Antigravity chat sessions |
| `/api/conversations/:id` | `GET` | Get parsed chat messages & active model |
| `/api/conversations/new` | `POST` | Start a new chat (`{ prompt, model }`) |
| `/api/conversations/:id/send` | `POST` | Send message (`{ content }`) |
| `/api/models` | `GET` | List available AI models/tiers |
| `/api/upload` | `POST` | Upload attachment (`{ filename, base64 }`) |
| `/api/screenshot` | `GET` | Capture PC screen JPEG (`?q=60`) |
| `/api/remote/input` | `POST` | Send mouse/keyboard input |
| `/api/git/status` | `GET` | Git changed files & `+/-` line counts |
| `/api/git/diff` | `GET` | Unified diff (`?file=...`) |
| `/api/git/discard` | `POST` | Discard file or all working changes |
| `/api/git/pull` / `commit` / `push` | `POST` | Git sync operations |
| `/api/exec` | `POST` | Execute shell command in workspace |
| `/api/clipboard` | `GET` / `POST` | Read or write Windows clipboard |
| `ws://<ip>:7890/?token=...` | `WS` | Real-time chat updates & binary/JSON live screen stream |

---

## Security
- Traffic stays on your local Wi-Fi/LAN (or encrypted WireGuard mesh when using Tailscale).
- Every HTTP/WebSocket request is verified in constant time (`crypto.timingSafeEqual`) against the random pairing token stored locally in `.bridge-token` (gitignored).
- UDP discovery does not broadcast tokens by default (set `AGY_DISCOVER_TOKEN=1` only if you want zero-click token discovery on a trusted home LAN).
- Never commit `.bridge-token` or `.agy-env.json`.

## License
[MIT](LICENSE)
