#!/usr/bin/env python3
"""
Sia Local Neural Voice Engine (Kokoro-82M via kokoro-onnx).
Serves ultra-natural, human-sounding speech locally on 127.0.0.1:18421
with thread-safe ONNX inference and low-latency LRU phrase caching.
"""
from collections import OrderedDict
import io
import json
import os
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import soundfile as sf
from kokoro_onnx import Kokoro

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
MODELS_DIR = os.path.join(BASE_DIR, "models")
MODEL_PATH = os.path.join(MODELS_DIR, "kokoro-v1.0.onnx")
VOICES_PATH = os.path.join(MODELS_DIR, "voices-v1.0.bin")
PORT = int(os.environ.get("SIA_VOICE_PORT", os.environ.get("AETHER_VOICE_PORT", "18421")))

print(f"[Sia Voice] Loading Kokoro-82M from {MODELS_DIR}...", flush=True)
kokoro = Kokoro(MODEL_PATH, VOICES_PATH)
inference_lock = threading.Lock()

# Small in-memory WAV cache for short repeated replies (< 2ms response)
MAX_CACHE_ITEMS = 64
MAX_CACHE_TEXT_LEN = 160
wav_cache: "OrderedDict[tuple[str, str, float], bytes]" = OrderedDict()
cache_lock = threading.Lock()


def infer_lang(voice_id: str) -> str:
    if voice_id.startswith("b"):
        return "en-gb"
    return "en-us"


def synthesize_wav(text: str, voice: str, speed: float) -> bytes:
    speed_key = round(speed, 2)
    cache_key = (text, voice, speed_key)

    if len(text) <= MAX_CACHE_TEXT_LEN:
        with cache_lock:
            cached = wav_cache.get(cache_key)
            if cached is not None:
                wav_cache.move_to_end(cache_key)
                return cached

    with inference_lock:
        samples, sample_rate = kokoro.create(
            text,
            voice=voice,
            speed=speed_key,
            lang=infer_lang(voice),
        )

    buf = io.BytesIO()
    sf.write(buf, samples, sample_rate, format="WAV", subtype="PCM_16")
    wav_bytes = buf.getvalue()

    if len(text) <= MAX_CACHE_TEXT_LEN:
        with cache_lock:
            wav_cache[cache_key] = wav_bytes
            wav_cache.move_to_end(cache_key)
            while len(wav_cache) > MAX_CACHE_ITEMS:
                wav_cache.popitem(last=False)

    return wav_bytes


# Warm up once on startup so first real user reply is instant
try:
    synthesize_wav("Ready.", voice="af_heart", speed=1.02)
except Exception as exc:
    print(f"[Sia Voice] Warmup note: {exc}", flush=True)
print(f"[Sia Voice] Ready on http://127.0.0.1:{PORT}", flush=True)


class ReusableThreadingHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True


class VoiceHandler(BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        pass

    def _send_json(self, code: int, payload: dict):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/health":
            self._send_json(200, {"status": "ready", "engine": "kokoro-82m"})
        else:
            self._send_json(404, {"error": "not found"})

    def do_POST(self):
        if self.path != "/speak":
            self._send_json(404, {"error": "not found"})
            return

        try:
            length = int(self.headers.get("Content-Length", "0"))
            if length <= 0 or length > 65536:
                self._send_json(413, {"error": "invalid payload size"})
                return
            raw = self.rfile.read(length)
            data = json.loads(raw.decode("utf-8"))
            text = (data.get("text") or "").strip()[:4000]
            voice = (data.get("voice") or "af_heart").strip()[:64]
            speed = float(data.get("speed") or 1.04)
            speed = max(0.75, min(1.35, speed))

            if not text:
                self._send_json(400, {"error": "empty text"})
                return

            wav_bytes = synthesize_wav(text, voice, speed)

            self.send_response(200)
            self.send_header("Content-Type", "audio/wav")
            self.send_header("Content-Length", str(len(wav_bytes)))
            self.end_headers()
            self.wfile.write(wav_bytes)
        except BrokenPipeError:
            pass
        except Exception as exc:
            print(f"[Sia Voice] Error: {exc}", file=sys.stderr, flush=True)
            try:
                self._send_json(500, {"error": str(exc)})
            except Exception:
                pass


if __name__ == "__main__":
    server = ReusableThreadingHTTPServer(("127.0.0.1", PORT), VoiceHandler)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
