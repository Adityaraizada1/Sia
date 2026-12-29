# Sia — Native macOS Personal AI Assistant

**Sia** is a sleek, zero-delay, voice-first, 100% local personal AI assistant for Apple Silicon macOS powered by **SwiftUI, Metal Liquid Glass HUD, On-Device Speech Recognition, Pipelined Kokoro-82M Neural Voice, and Streaming Ollama**.

## Key Capabilities

- **Zero-Delay Instant Wake (`"Sia"` or `"Hey Sia"`)**: Responds immediately when you call her name using top-hypothesis scanning, low-latency `.search` STT, warm audio engine, and word-boundary protection — plus adaptive silence endpointing so commands execute without lag.
- **Smart Option (`⌥`) Trigger & Quick Type (`⌘K`)**: Double-tap **`⌥ ⌥`** anywhere on macOS to toggle listening, **Hold `⌥`** for Push-to-Talk, or switch instantly to Spotlight-style typing. Press `Esc` to dismiss.
- **Streaming AI + Pipelined Neural Voice (`Kokoro-82M`)**: Streams local Ollama tokens live into the HUD with 15-minute memory keep-alive while speaking sentence-by-sentence with Kokoro-82M (with thread-safe inference and LRU phrase caching).
- **Action-First Reliability & Compound Commands**:
  - **Apps & Browser**: *"Sia, open Spotify and turn volume to 60"*, *"Open Chrome and play Interstellar theme on YouTube"*, *"Open github.com"*, *"Open Downloads"*
  - **Timers & Reminders**: *"Sia, set a timer for 5 minutes"*, *"Remind me in 10 minutes to take a break"*, *"How much time is left on my timer?"*
  - **Quick Voice Notes**: *"Sia, note down call Alex at 5"*, *"Read my notes"*
  - **Clipboard-Aware AI**: *"Sia, summarize what I copied"*, *"Fix grammar in my clipboard and copy it"*
  - **Mac Power Controls**: Screenshots (*"Take a screenshot"*), Media (*"Pause music"*, *"Next track"*), Brightness (*"Brightness up"*), Volume, Dark Mode, Minimize/Show Desktop, Lock Screen, Empty Trash, Spotlight File Search (*"Find file resume"*)
  - **Instant Math & Conversions**: *"What's 18 percent of 450?"*, *"Convert 100 km to miles"*
  - **Live Mac Telemetry**: *"What all tasks are running on my laptop?"*, *"What's my battery?"*, *"How much storage is left?"*
- **Clean Liquid Glass HUD**: Smooth ProMotion spring entrance & retraction, pure 60fps iridescent Metal orb (auto-paused when hidden for zero idle GPU usage), action confirmation badges, one-click Copy, and live timer chips.

## Launch
```bash
open /Applications/Sia.app
```
To rebuild, install to `/Applications/Sia.app`, and launch:
```bash
cd ~/Documents/Sia && ./scripts/run.sh
```
