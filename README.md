# Sia — Native macOS Personal AI Assistant

**Sia** is a fast, 100% local, privacy-first personal AI assistant built natively for macOS (Apple Silicon) with **SwiftUI, Metal Liquid Cloud Orb, Apple Liquid Glass HUD, On-Device Speech Recognition, Kokoro-82M Neural Voice, and Streaming Ollama**.

No cloud API keys required. Everything — speech recognition, AI reasoning, Mac automation, and neural voice synthesis — runs locally on your Mac.

---

## Features

- **Live Web Search & Grounded Answers**:
  - Say *"Sia, search on web for ..."*, *"Search the web for ..."*, or ask about live news, weather, prices, or current events.
  - Fetches live web results (DuckDuckGo, Google News RSS, Wikipedia, Open-Meteo weather), synthesizes a concise factual spoken summary, and displays **expandable, clickable web result cards** plus a one-click **Open on Web** button inside the HUD.
- **Smart Video & Media Volume Ducking + Echo Cancellation**:
  - Enables hardware Acoustic Echo Cancellation (AEC) on built-in MacBook mic + speakers and media-aware STT buffer recycling so calling *"Sia"* responds even while a YouTube video or music is playing.
  - Automatically lowers playing video/media/system volume when Sia appears, and smoothly restores the exact original volume when Sia finishes or disappears if you stay silent.
- **First-Try Instant Wake (`"Sia"` or `"Hey Sia"`)**:
  - Automatically adapts to your Mac's native English locale (`en_IN`, `en_US`, `en_GB`, etc.).
  - Inspects multiple speech hypotheses and per-word `alternativeSubstrings` with word-boundary safety so calling `"Sia"` or `"Hey Sia"` responds on the first try without false triggers.
  - Voice-activity-aware standby refresh prevents macOS speech recognizer hibernation, and adaptive silence endpointing executes commands smoothly without awkward pauses.
- **Liquid Glass HUD & ChatGPT-Voice-Style Fluid Sphere**:
  - Real-time 60fps Metal domain-warped sky-blue & pearl-white fluid cloud sphere with organic voice-reactive ripples (auto-pauses GPU rendering when hidden).
  - Compact Apple Liquid Glass pill that hugs live transcripts tightly and expands smoothly into a response card.
- **Multiple Summon Modes**:
  - **Voice**: Say `"Sia"` or `"Hey Sia"` (supports one-shot phrasing like *"Sia, open Spotify and turn volume to 60"*).
  - **Global Option Key (`⌥`)**: Double-tap `⌥ ⌥` anywhere on macOS to toggle listening, or **Hold `⌥`** for Push-to-Talk.
  - **Quick Type (`⌘K`)**: Spotlight-style floating typing bar (also accessible via the Menu Bar or hover button).
  - Press **`Esc`** anytime to dismiss.
- **Streaming Local AI + Pipelined Neural Voice (`Kokoro-82M`)**:
  - Streams local Ollama responses token-by-token into the HUD while keeping the model warm in memory (`keep_alive: "15m"`).
  - Synthesizes and plays speech sentence-by-sentence via local Kokoro-82M ONNX (8 selectable voices + sub-millisecond LRU cache for repeated confirmations).
- **Action-First Mac Automation & Productivity**:
  - **Apps & Browser**: Open/quit any installed app, open any URL or website, Google search, or auto-play YouTube videos in Chrome/Safari/Arc/Brave.
  - **Compound Commands**: Chain actions in one sentence (*"Sia, open VS Code and open Terminal"*, *"Mute and toggle dark mode"*).
  - **Timers & Reminders**: *"Sia, set a timer for 5 minutes"*, *"Remind me in 10 minutes to stretch"*, *"How much time left on my timer?"* — with live countdown badges, notifications, chime, and spoken alert.
  - **Quick Voice Notes**: *"Sia, note down call Alex at 5"*, *"Read my notes"*, *"Clear my notes"*.
  - **Clipboard-Aware AI**: *"Sia, summarize what I copied"*, *"Fix grammar in my clipboard and copy it"*.
  - **System Controls**: Volume, Mute, Brightness, Dark Mode, Media Playback (Spotify / Apple Music / Chrome video), Screenshots (saved to Desktop + copied to clipboard), Minimize Window, Show Desktop, Lock Screen, Sleep Display, Empty Trash.
  - **Files & Folders**: Create folders/files anywhere, open standard Finder folders (`Downloads`, `Desktop`, `Documents`), and Spotlight file search (*"Find file resume"*).
  - **Live Mac Telemetry & Instant Math**: Live CPU/RAM/Battery/Running Apps/Local Dev Ports dashboard + zero-latency local calculator & unit conversions (*"18% of 450"*, *"Convert 100 km to miles"*).

---

## Prerequisites

- **macOS 15.0+** (Apple Silicon Mac recommended; macOS 26+ enables native refractive Liquid Glass)
- **Xcode** or **Xcode Command Line Tools** (`xcode-select --install`)
- **Python 3.11 or 3.12** (for the local Kokoro-82M neural voice engine)
- **Ollama** (optional, for open-ended AI conversation & clipboard summarization): [ollama.com](https://ollama.com)

---

## Setup & Installation

### 1. Clone the Repository
```bash
git clone https://github.com/<your-username>/Sia.git ~/Documents/Sia
cd ~/Documents/Sia
```

### 2. Set Up the Local Neural Voice Engine (Kokoro-82M)
This creates a local Python virtual environment inside `voice-engine/.venv` and downloads the quantized Kokoro-82M ONNX weights (~120 MB) into `voice-engine/models/` (excluded from Git):

```bash
./voice-engine/setup.sh
```

> **Note:** If you skip this step, Sia still works automatically using macOS's built-in system voice (`AVSpeechSynthesizer`).

### 3. Set Up Local Ollama (Optional, Recommended)
Install and start [Ollama](https://ollama.com), then pull a fast local model:

```bash
# Lightweight & ultra-fast (~1 GB RAM)
ollama pull qwen2.5:1.5b

# Or for richer reasoning & native tool calling (16 GB+ Macs)
ollama pull qwen2.5:7b
```

Make sure Ollama is running (`ollama serve` or launch the Ollama macOS app).

### 4. Build, Install & Launch `Sia.app`
Run the build & install script — this compiles the Swift release binary, generates the Retina app icon, installs `Sia.app` into `/Applications`, and launches it:

```bash
./scripts/run.sh
```

To build only `build/Sia.app` without installing to `/Applications`:
```bash
./scripts/build-app.sh
```

### 5. Grant macOS Permissions (First Launch)
On first launch, Sia's onboarding sheet guides you through enabling three macOS privacy permissions (all processed locally on your Mac):
1. **Microphone** — Listens on your default Mac microphone for `"Sia"` / `"Hey Sia"` and voice commands.
2. **Speech Recognition** — Runs Apple's on-device speech-to-text privately on your Mac.
3. **Accessibility** — Enables the global Option (`⌥`) key trigger across all apps and full-screen spaces.

> **Tip:** If you rebuild `Sia.app` later and the global `⌥` hotkey stops responding, open **System Settings → Privacy & Security → Accessibility**, toggle Sia off and back on, and click **Reconnect** in Sia Settings.

---

## Example Commands

| Category | Try Saying |
| :--- | :--- |
| **Web Search** | *"Sia, search on web for SpaceX Starship launch"* · *"What's the weather in Tokyo?"* |
| **Apps & Web** | *"Sia, open Google Chrome and play lo-fi beats on YouTube"* |
| **Compound Actions** | *"Sia, open Spotify and set volume to 50 percent"* |
| **Timers & Reminders** | *"Sia, remind me in 10 minutes to take a break"* |
| **Quick Notes** | *"Sia, note down review pull request tonight"* · *"Read my notes"* |
| **Clipboard AI** | *"Sia, summarize what I copied"* · *"Fix grammar in my clipboard and copy it"* |
| **Files & Folders** | *"Sia, create a folder called Projects in Documents"* · *"Find file resume"* |
| **Mac Controls** | *"Sia, take a screenshot"* · *"Toggle dark mode"* · *"Pause music"* · *"Brightness up"* |
| **System Status** | *"Sia, what all tasks are running on my laptop?"* · *"What's my battery?"* |
| **Instant Math** | *"Sia, what is 18 percent of 450?"* · *"Convert 100 kilometers to miles"* |

---

## Architecture

```text
Sia/
├── Package.swift                      # SwiftPM manifest (macOS 15+, Swift 6 toolchain)
├── Sources/Sia/
│   ├── App/
│   │   ├── SiaApp.swift               # App lifecycle, Menu Bar iris icon, single-instance guard
│   │   ├── SiaCoordinator.swift       # Central orchestrator (wake, streaming AI, TTS, timers, HUD)
│   │   └── PermissionsManager.swift   # Microphone, Speech & Accessibility permission manager
│   ├── Audio/
│   │   ├── AudioDuckingManager.swift  # Smooth CoreAudio & media player volume ducking/restore
│   │   ├── AudioVoiceEngine.swift     # Locale-aware STT, AEC, instant wake spotting & endpointing
│   │   ├── VoiceSynthesizer.swift     # Pipelined Kokoro-82M streaming TTS + system fallback
│   │   └── SoundFX.swift              # Pre-warmed procedural chimes (< 5ms latency)
│   ├── Brain/
│   │   ├── SiaBrain.swift             # Action-first router, compound commands, clipboard & Ollama AI
│   │   └── OllamaClient.swift         # Streaming NDJSON Ollama HTTP client with 15m keep_alive
│   ├── Hotkey/
│   │   └── OptionKeyMonitor.swift     # Global CGEventTap Option (⌥) & Escape key monitor
│   ├── Models/
│   │   └── AssistantState.swift       # State machine, settings, timers, notes & snapshot models
│   ├── Shaders/
│   │   └── MetalOrbView.swift         # 60fps Metal domain-warped liquid cloud sphere
│   ├── Tools/
│   │   ├── MacSystemInspector.swift   # App launching, browser/YouTube, media, files, telemetry, safe math
│   │   ├── WebSearchService.swift     # Multi-source live web search, news RSS, Wikipedia & weather
│   │   └── SiaProductivityStore.swift # Native countdown timers, notifications & persistent notes
│   └── UI/
│       ├── AssistantHUDView.swift     # Liquid Glass floating pill, quick type & response card
│       ├── FloatingHUDPanel.swift     # Non-activating borderless NSPanel with safe transitions
│       └── MenuBarAndSettingsViews.swift # Menu Bar popover, Settings & Onboarding views
├── voice-engine/
│   ├── setup.sh                       # Installs kokoro-onnx + downloads model weights locally
│   └── server.py                      # Local HTTP TTS server (127.0.0.1:18421) with LRU cache
└── scripts/
    ├── build-app.sh                   # Compiles release binary & assembles Sia.app
    ├── generate-icon.swift            # Programmatically generates Retina AppIcon.icns
    └── run.sh                         # Builds, installs to /Applications & relaunches Sia
```

---

## Troubleshooting

- **Wake word isn't picking up my voice**:
  - Open **Sia Settings → Wake & Hotkey** to verify **Instant Name Wake** is on and check the detected **Speech Locale** and **Last heard** diagnostic readout.
  - Ensure your default macOS input microphone is selected in **System Settings → Sound → Input**.
- **Voice falls back to System Voice instead of Kokoro-82M**:
  - Run `./voice-engine/setup.sh` to verify `voice-engine/.venv` and `voice-engine/models/` exist, then click **Reconnect** in **Sia Settings → Voice**.
- **Open-ended AI says "Native Mac Mode"**:
  - Start Ollama (`ollama serve` or open the Ollama app) and ensure at least one model is pulled (`ollama list`), then click **Check** in **Sia Settings → Local AI**.

---

## Privacy & Security

- All voice transcription, LLM inference, voice synthesis, and quick notes stay **100% on your local machine** (`127.0.0.1`).
- No telemetry, no analytics, and no external API keys are stored or transmitted.
