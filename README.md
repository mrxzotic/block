<div align="center">

<p>
  <b>English</b> · <a href="./README.ru.md">Русский</a>
</p>

<img src="./docs/assets/hero.png" alt="Block - Local-first personal OS layer for macOS" width="100%" />

<h1>Block</h1>

<p>
  <b>One lightweight native macOS app that replaces 5 paid utilities and cloud bots.</b><br />
  Live multi-speaker call transcripts, 35 ms local voice commands, Spotlight/Raycast launcher, day-in-% analytics, screenshot OCR/PII redaction, window scenes, and a two-way MCP bridge for coding agents - 100% on your Mac.
</p>

<p>
  <img src="https://img.shields.io/badge/macOS-15%2B%20Apple%20Silicon-111114?style=flat-square&logo=apple&logoColor=white" alt="macOS 15+ Apple Silicon" />
  <img src="https://img.shields.io/badge/Swift-6.0%20Native-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6 Native" />
  <img src="https://img.shields.io/badge/Privacy-100%25%20Local%20%C2%B7%200%20Cloud-2EB872?style=flat-square" alt="100% Local" />
  <img src="https://img.shields.io/badge/MCP-10%20Agent%20Tools-6BAEF5?style=flat-square" alt="10 MCP Tools" />
  <img src="https://img.shields.io/badge/License-MIT-7C6CE0?style=flat-square" alt="MIT License" />
</p>

<p>
  <a href="#who-this-is-for">Who It's For</a> ·
  <a href="#1-live-multi-speaker-meetings-no-bots-no-blackhole">Meetings</a> ·
  <a href="#2-command-bar--day--analytics--builder-radar">Launcher & Day %</a> ·
  <a href="#3-screenshot-reflex-voice-over-cursor--window-scenes">Screen & Windows</a> ·
  <a href="#4-two-way-mcp-bridge-for-ai-agents-block-mcp">MCP Bridge</a> ·
  <a href="#quick-start-60-seconds">Quick Start</a>
</p>

</div>

---

## What Is Block? (In Plain English)

Most macOS power users end up paying for five separate apps that all want your microphone, screen, and private notes in their cloud: a call bot for Zoom/Meet, a Raycast/Spotlight launcher, a window manager, a screenshot OCR/blur tool, and a note-taking app.

**Block merges the daily essentials into one native Swift 6 app (~9 MB binary) where everything stays on your SSD:**
- Every note, meeting transcript, voice memo, and bug packet is a plain **Markdown file in `~/Block`** (indexed locally with SQLite FTS5 + on-device vectors).
- Every speech model (`GigaAM v3`, `Qwen3-ASR`, `Whisper Turbo`, `Parakeet v3`) runs locally on Apple Silicon in an isolated worker that shuts down automatically when idle.
- There are **zero subscriptions**, **zero cloud AI wrappers**, and **zero awkward recording bots joining your client calls**.

---

## Who This Is For

- **Founders, sales & product leads on calls all day** who want a Granola-like live transcript by speaker right next to Zoom, Google Meet, or Telegram calls without inviting a third-party bot or setting up virtual audio drivers.
- **Builders working with Claude Code, Codex, or Antigravity** who want a two-way bridge: agents ping your Mac's notch/island when a build finishes, and one hotkey (`⌃⌥B`) sends a redacted window screenshot + browser URL + voice explanation straight into MCP.
- **macOS power users** who want instant window snapping, full multi-app window scenes, real-time FX/currency math, a clean "where did my day actually go in %?" breakdown, and 1-click screenshot-to-Google-Sheets tables.

---

## 1. Live Multi-Speaker Meetings (No Bots, No BlackHole)

<p align="center">
  <img src="./docs/assets/meetings.png" alt="Block Live Multi-Speaker Meetings and Floating Companion" width="100%" />
</p>

- **Native CoreAudio capture (`AudioHardwareCreateProcessTap`)**: records your microphone and system call audio (Zoom, Google Meet, Telegram, FaceTime, browser calls) directly on macOS 15+ without BlackHole or bots.
- **Watch the transcript live while talking**: open the compact floating **Call Companion** (`⌃⌥M`) on top of your call window to read live turns, jot notes into the same Markdown file, click any speaker name to rename them (`Speaker 1 -> Victor`), or right-click any single utterance to reassign its speaker.
- **Collapsible chapters & clean Markdown**: organize calls with numbered collapsible sections (`1.`, `2.`, `3.`), filter by speaker, copy formatted text in 1 click, or browse everything later inside `~/Block/meetings/`.
- **Built for real calls**: local 32-dim acoustic speaker clustering separates multiple remote voices, automatically disables speaker bleed suppression on AirPods/headphones, handles AirPods `A2DP <-> HFP` sample-rate switches mid-call, and checkpoints safely to disk every 8 seconds.

---

## 2. Command Bar (`⌘ Space`) + Day `%` Analytics + Builder Radar

<p align="center">
  <img src="./docs/assets/command-day-radar.png" alt="Block Command Bar, Day Percent Analytics and Builder Radar" width="100%" />
</p>

- **Fast local launcher**: apps (including macOS Cryptex apps like Safari), System Settings, instant calculator & live FX (`1500 usd in rub`, `0.2 btc`), visited pages, and hybrid search over `~/Block`.
- **`Tab` -> 3D Web Search**: smoothly rotates the 3D isometric Block cube into ocean-blue Web Search mode (`Google`, `GitHub`, `YouTube`, `Yandex`, or direct domain open) with cached 64px favicons and bang prefixes (`g `, `gh `, `yt `, `ya `).
- **`↓` -> Your Day in `%` (100% Local)**: see exactly how your day splits across `Code & Agents`, `Reading & Research`, `Business & Docs`, `Comms`, `Calls`, and `Media` with AFK pause filtering, a 48-slot 24h activity ribbon, top apps, and visited pages/docs. Also exposed as a `<5 ms` loopback new-tab dashboard at `http://127.0.0.1:47777` and a ghost Hover Peek under the notch.
- **High-signal Builder Radar**: pulls trending Hugging Face models (auto-deduplicating GGUF quant mirrors), stable GitHub tool releases (`Claude Code`, `Codex CLI`, `Ollama`, `llama.cpp`, `MLX LM`, `uv`, `Remotion`), and builder Hacker News launches while filtering out corporate PR essays and policy noise. Subscribe directly from `⌘ Space` via `@telegram_channel`, `gh owner/repo`, `rss <url>`, or `watch <url>` for page-diff alerts.
- **Zero-network clipboard decoder**: automatically detects and decodes dirty UTM links, Unix timestamps, JWT payloads, Base64 strings, and HEX colors right inside `⌘ Space`.

---

## 3. Screenshot Reflex, Voice Over Cursor & Window Scenes

<p align="center">
  <img src="./docs/assets/island-screen-mcp.png" alt="Screenshot Reflex, Voice Over Cursor, Window Scenes and block-mcp" width="100%" />
</p>

### 2.5-Second Screenshot Reflex (`⌘⇧4` / `⌃⌘⇧4`)
Take any normal macOS screenshot and Block's hardware island quietly surfaces 4 actions for 2.5 seconds (don't touch it and it disappears without stealing focus):
- **Table (`TSV`)**: spatial Apple Vision X/Y grid reconstruction copies rows & columns straight into your clipboard so `⌘V` lands in real Google Sheets / Excel cells (with spreadsheet formula-prefix protection).
- **Redact PII**: irreversibly destroys API keys (`sk-...`, `sk_live_...`, `ghp_...`, `lin_api_...`, `xox...`, Telegram tokens, JWTs, DB URI passwords), bank cards, emails, and phones with a charcoal pixel mosaic (updating both clipboard and the saved Desktop PNG).
- **Cutout**: foreground subject extraction on Apple Neural Engine (`VNGenerateForegroundInstanceMaskRequest`) -> transparent PNG in clipboard.
- **Text**: clean line-ordered OCR straight to clipboard.

### Voice Over Cursor (`⌥ Space`)
Hover your mouse over any window, Zoom slide, chart, or PDF, press `⌥ Space`, and speak:
- `grab text` / `забери текст` -> OCRs the window under the cursor to clipboard.
- `table` / `таблицей` -> spatial TSV to clipboard.
- `sum numbers` / `посчитай сумму` -> extracts currency/decimal numbers by cell (ignoring dates, times, and list numbers) and copies the total.
- `remember screen` / `запомни экран` -> saves screenshot + OCR + active browser URL into `~/Block`.

### Raycast/Rectangle Window Snapping + Named Window Scenes
- Snap windows with `⌘⌥ ← → ↑ ↓` (repeated presses cycle `1/2 -> 2/3 -> 1/3`), `⌘⌥ ↩` (maximize/center), `⌘⌥ ⌫` (undo), and `⌃⌥⌘ ← →` (next display).
- Save full multi-app layouts across displays (`save scene Code` / `сохрани сцену Код`) and restore them in ~150 ms via voice (`code mode` / `режим кода`) or `⌘ Space` - launching missing apps and preserving interleaved Z-order.

---

## 4. Two-Way MCP Bridge for AI Agents (`block-mcp`)

```mermaid
flowchart LR
    U["You (Voice ⌃⌥B / Meetings / Notes)"] --> B["Block.app (macOS Native)"]
    B <--> V["~/Block (Markdown + SQLite FTS5)"]
    B <--> IPC["AgentBridge IPC (JSON + Distributed Notifications)"]
    IPC <--> MCP["block-mcp (10 stdio MCP tools)"]
    V <--> MCP
    MCP <--> A["Claude Code · Codex · Antigravity"]
    MCP -- "block_notify -> Island Pill" --> B
```

- **Agents -> Your Mac Island (`block_notify`)**: long build finished or agent needs input? It lights up a clean status pill on Block's island. Clicking it activates the exact terminal/IDE window that sent the notification.
- **Voice Bug Packets -> Agents (`⌃⌥B` or `bug: ...`)**: spot a broken button? Press `⌃⌥B` and describe it in 3 seconds. Block captures the window screenshot, active browser URL, OCR text, and your voice transcript, automatically scrubs API keys/secrets from PNG + OCR + Markdown, and exposes the structured packet to agents via `block_bugs_list` / `block_bug_get` / `block_bug_resolve`.
- **1-click setup**: `./scripts/bundle_app.sh` links `~/.local/bin/block-mcp`, and `Settings -> Models -> Storage` includes a 1-click installer/verifier for both `Claude Code` (`~/.claude.json`) and `Codex` (`~/.codex/config.toml`).

<details>
<summary><b>All 10 <code>block-mcp</code> tools</b></summary>

| Tool | Purpose |
|---|---|
| `block_notify` | Show a live status pill on the Block Island (click focuses the calling IDE/terminal) |
| `block_bugs_list` | List open or resolved voice + screenshot bug packets |
| `block_bug_get` | Fetch full bug packet (redacted PNG path, OCR, active URL, voice transcript) |
| `block_bug_resolve` | Mark bug packet resolved, append note to `~/Block`, and ping Island (`--allow-write`) |
| `block_live_context` | Read the currently recording (or latest) multi-speaker meeting transcript + open bugs |
| `block_search` | Hybrid FTS5 + local vector search across `~/Block` |
| `block_recent` | List recent notes, voice memos, screenshots, tasks, and meetings |
| `block_get` | Retrieve full Markdown body, OCR text, tags, and asset path by ULID |
| `block_capture` | Save a new note/task/meeting directly into `~/Block` (`--allow-write`) |
| `block_stats` | Return item counts, open bugs, live meeting status, and disk paths |

</details>

---

## Local Speech Models

Block manages local ASR models directly in **Settings -> Models** (download, delete with shared Hugging Face blob cleanup, switch independently for Commands vs Dictation/Meetings):

| Model | Engine | Latency (M4) | Languages | Notes |
|---|---|---|---|---|
| **GigaAM v3** *(Default)* | ONNX CPU (`onnx-asr`) | ~35 ms | RU | Zero Metal VRAM, SOTA Russian accuracy |
| **Qwen3-ASR 0.6B** | MLX 8-bit | ~185 ms | RU + EN | Supports custom hotword vocabulary |
| **Whisper Large v3 Turbo** | MLX | ~320 ms | 99 langs | High-accuracy multilingual dictation |
| **Whisper Small** | MLX | ~210 ms | 99 langs | Compact RAM footprint |
| **Parakeet TDT 0.6B v3** | MLX Metal | ~110 ms | EN / 25 EU | Fast English & European speech |

---

## Hotkeys Cheat Sheet

| Shortcut | Action |
|---|---|
| `⌘ Space` | Open Block Command Bar (`↓` Day `%` & Radar · `Tab` 3D Web Search · `⌘↩` save note) |
| `⌥ Space` | Voice command / dictation / voice-over-cursor (`GigaAM v3`) |
| `⌃⌥ M` | Toggle floating **Live Call Companion** (`Always on Top`) |
| `⌃⌥ B` | Capture **Voice + Screenshot Bug Packet** straight into `block-mcp` |
| `⌘⌥ ← → ↑ ↓` | Snap window left / right / top / bottom (repeat to cycle `1/2 -> 2/3 -> 1/3`) |
| `⌘⌥ ↩` / `⌘⌥ ⌫` | Maximize / center window · Undo last snap |
| `⌃⌥⌘ ← →` | Move active window to next / previous display |
| `⌘ 1..6` | Switch tabs inside Block (`Stream`, `Meetings`, `Day %`, `Settings`, ...) |
| `⌥ J` / `⌥ I` | Open main Block window / Capture clipboard text or image |

---

## Quick Start (60 Seconds)

**Requirements:** macOS 15+ (Apple Silicon M1/M2/M3/M4), Swift 6 (`xcode-select --install`), Python 3.10+.

```bash
# 1. Clone the repository
git clone https://github.com/mrxzotic/block.git
cd block

# 2. Set up the isolated local voice worker (~/.local/share/parakeet-mlx)
#    Use --all to also install MLX backends (Qwen3-ASR, Whisper, Parakeet)
./scripts/setup_voice_env.sh

# 3. Build, package, sign Block.app + block-mcp, and link ~/.local/bin/block-mcp
./scripts/bundle_app.sh

# 4. Launch Block
open dist/Block.app
```

> **Note on macOS permissions:** On first use, macOS will ask for **Microphone** (voice & meetings), **Accessibility** (window snapping, scenes, active browser context), **System Audio Recording** (remote call participants), and **Screen Recording** (voice-over-cursor & bug screenshots). Everything stays strictly local on your Mac.

### Connect `block-mcp` to Claude Code / Codex / Any MCP Client

Click **Connect Claude & Codex** in `Block -> Settings -> Models -> Storage`, or add manually:

```json
{
  "mcpServers": {
    "block": {
      "command": "/Users/<you>/.local/bin/block-mcp",
      "args": ["--allow-write"]
    }
  }
}
```

### Run Tests

```bash
swift test
```

---

## Architecture

- [`Sources/JarvisCore`](./Sources/JarvisCore) -> Storage engine (`~/Block` Markdown + SQLite FTS5 + local vectors), `MeetingModels` & 32-dim acoustic voiceprint clusterer, `VisionScreenshotTools` (spatial TSV, irreversible PII redaction, Neural Engine cutout, screen math), and `AgentBridge` IPC + MCP client configurator.
- [`Sources/JarvisApp`](./Sources/JarvisApp) -> Native SwiftUI/AppKit macOS client (`CommandBar`, `IslandRootView`, `MeetingCaptureService`, `MeetingWorkspaceView`, `DayTelemetry`, `WindowManager`, `ScreenAndScreenshotEngine`, `LocalDashboardServer`).
- [`Sources/JarvisMCP`](./Sources/JarvisMCP) -> Standalone stdio JSON-RPC 2.0 MCP server (`block-mcp`).
- [`scripts/parakeet_worker.py`](./scripts/parakeet_worker.py) -> Isolated local ASR worker with automatic idle TTL shutdown.

---

## License

[MIT](./LICENSE) · Bundled dot-matrix font [`MatrixSansPrint-Regular.ttf`](./Resources/Fonts/MatrixSans-OFL.txt) is licensed under SIL OFL 1.1.
