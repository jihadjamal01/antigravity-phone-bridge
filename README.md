# Antigravity Phone Bridge

Connect your Android phone to Antigravity CLI, Git, Terminal, Clipboard, and Remote PC Screen over local Wi-Fi.

## Structure
- `pc-bridge/` — Node.js LAN HTTP/WebSocket server + native Windows remote worker (`RemoteWorker.cs`).
- `mobile-apk/` — Flutter Android client (`lib/main.dart`).

## Quick Start (PC - Windows)
1. Install **Node.js** and **Antigravity**.
2. Open `pc-bridge/` and double-click `install.bat` (or run `npm install && node server.js`).

## Quick Start (Phone - Android)
1. Build or install the APK from `mobile-apk/` (`flutter build apk --release`).
2. Connect phone and PC to the same Wi-Fi and open the app — it auto-discovers your PC.
