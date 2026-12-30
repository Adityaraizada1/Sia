#!/usr/bin/env python3
"""
Sia Local Neural Voice & Speech Engine:
- TTS: Kokoro-82M via kokoro-onnx (127.0.0.1:18421 /speak)
- STT: NVIDIA Parakeet TDT 0.6B via parakeet-mlx on Apple Silicon Metal (127.0.0.1:18421 /transcribe)
"""
from collections import OrderedDict
import io
import json
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np
import soundfile as sf
from kokoro_onnx import Kokoro

try:
    import mlx.core as mx
    from parakeet_mlx import from_pretrained as parakeet_from_pretrained
    from parakeet_mlx.audio import get_logmel
    PARAKEET_INSTALLED = True
except Exception:
    mx = None
    parakeet_from_pretrained = None
    get_logmel = None
    PARAKEET_INSTALLED = False

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
MODELS_DIR = os.path.join(BASE_DIR, "models")
MODEL_PATH = os.path.join(MODELS_DIR, "kokoro-v1.0.onnx")
VOICES_PATH = os.path.join(MODELS_DIR, "voices-v1.0.bin")
PORT = int(os.environ.get("SIA_VOICE_PORT", os.environ.get("AETHER_VOICE_PORT", "18421")))
DEFAULT_STT_MODEL = os.environ.get("SIA_STT_MODEL", "mlx-community/parakeet-tdt-0.6b-v2")

print(f"[Sia Voice] Loading Kokoro-82M from {MODELS_DIR}...", flush=True)
kokoro = Kokoro(MODEL_PATH, VOICES_PATH)
tts_lock = threading.Lock()

# Small in-memory WAV cache for short repeated replies (< 2ms response)
MAX_CACHE_ITEMS = 64
MAX_CACHE_TEXT_LEN = 160
wav_cache: "OrderedDict[tuple[str, str, float], bytes]" = OrderedDict()
cache_lock = threading.Lock()

# NVIDIA Parakeet STT state (loaded asynchronously so TTS is ready immediately)
stt_lock = threading.Lock()
stt_model = None
stt_model_id = DEFAULT_STT_MODEL
stt_loading = False
stt_error = None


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

    with tts_lock:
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


def load_parakeet_model(model_id: str):
    global stt_model, stt_model_id, stt_loading, stt_error
    if not PARAKEET_INSTALLED or parakeet_from_pretrained is None:
        stt_error = "parakeet-mlx not installed"
        stt_loading = False
        return

    with stt_lock:
        if stt_model is not None and stt_model_id == model_id:
            stt_loading = False
            stt_error = None
            return
        stt_loading = True
        stt_error = None

    try:
        t0 = time.time()
        print(f"[Sia STT] Loading NVIDIA Parakeet ({model_id}) on Apple Silicon MLX...", flush=True)
        loaded = parakeet_from_pretrained(model_id)
        # Warm up MLX graph with 0.4s silence so first real voice command finishes in <100ms
        try:
            dummy = mx.zeros((int(16000 * 0.4),), dtype=mx.float32)
            mel = get_logmel(dummy, loaded.preprocessor_config)
            _ = loaded.generate(mel)
        except Exception as warm_exc:
            print(f"[Sia STT] Warmup note: {warm_exc}", flush=True)

        with stt_lock:
            stt_model = loaded
            stt_model_id = model_id
            stt_loading = False
            stt_error = None
        elapsed = int((time.time() - t0) * 1000)
        print(f"[Sia STT] NVIDIA Parakeet ready ({model_id}) in {elapsed}ms", flush=True)
    except Exception as exc:
        with stt_lock:
            stt_loading = False
            stt_error = str(exc)
        print(f"[Sia STT] Failed to load Parakeet ({model_id}): {exc}", file=sys.stderr, flush=True)


def resample_to_16k(audio: np.ndarray, src_sr: int, target_sr: int = 16000) -> np.ndarray:
    if src_sr == target_sr or len(audio) == 0:
        return audio.astype(np.float32, copy=False)
    duration = len(audio) / float(src_sr)
    target_len = max(1, int(round(duration * target_sr)))
    x_old = np.linspace(0.0, 1.0, num=len(audio), endpoint=False)
    x_new = np.linspace(0.0, 1.0, num=target_len, endpoint=False)
    return np.interp(x_new, x_old, audio).astype(np.float32)


def transcribe_pcm_float32(raw_bytes: bytes, sample_rate: int) -> tuple[str, int]:
    t0 = time.time()
    # Ensure byte length is a multiple of 4 (float32)
    usable = len(raw_bytes) - (len(raw_bytes) % 4)
    if usable <= 0:
        return "", 0
    audio = np.frombuffer(raw_bytes[:usable], dtype="<f4")
    if audio.size < 160:
        return "", 0

    with stt_lock:
        model = stt_model
        if model is None:
            raise RuntimeError("NVIDIA Parakeet STT is still loading.")
        target_sr = getattr(getattr(model, "preprocessor_config", None), "sample_rate", 16000)
        audio_16k = resample_to_16k(audio, sample_rate, int(target_sr))
        # Normalize very quiet mic captures gently without clipping
        peak = float(np.max(np.abs(audio_16k)))
        if 0.002 < peak < 0.25:
            audio_16k = np.clip(audio_16k * (0.45 / peak), -1.0, 1.0)

        minimum_samples = int(getattr(getattr(model, "preprocessor_config", None), "hop_length", 160))
        if len(audio_16k) < minimum_samples:
            return "", 0

        # Full-utterance in-memory inference on Apple Silicon Metal (zero disk/ffmpeg overhead)
        # Note: get_logmel requires float32 input because it views complex64 STFT bins as original_dtype.
        audio_mx = mx.array(audio_16k, dtype=mx.float32)
        mel = get_logmel(audio_mx, model.preprocessor_config)
        results = model.generate(mel)
        result = results[0] if results else None
        text = (getattr(result, "text", "") or "").strip()

    latency_ms = int((time.time() - t0) * 1000)
    return text, latency_ms


# Warm up Kokoro once on startup so first real user reply is instant
try:
    synthesize_wav("Ready.", voice="af_heart", speed=1.02)
except Exception as exc:
    print(f"[Sia Voice] Warmup note: {exc}", flush=True)

# Start NVIDIA Parakeet warmup in background immediately if installed
if PARAKEET_INSTALLED:
    threading.Thread(target=load_parakeet_model, args=(DEFAULT_STT_MODEL,), daemon=True).start()

print(f"[Sia Voice] Ready on http://127.0.0.1:{PORT} (Parakeet installed={PARAKEET_INSTALLED})", flush=True)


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
            self._send_json(200, {
                "status": "ready",
                "engine": "kokoro-82m",
                "stt_installed": PARAKEET_INSTALLED,
                "stt_ready": stt_model is not None,
                "stt_loading": stt_loading,
                "stt_model": stt_model_id,
                "stt_error": stt_error,
            })
        else:
            self._send_json(404, {"error": "not found"})

    def do_POST(self):
        if self.path == "/speak":
            self._handle_speak()
        elif self.path == "/transcribe":
            self._handle_transcribe()
        elif self.path == "/stt/model":
            self._handle_switch_stt_model()
        else:
            self._send_json(404, {"error": "not found"})

    def _handle_speak(self):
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
            print(f"[Sia Voice] Speak error: {exc}", file=sys.stderr, flush=True)
            try:
                self._send_json(500, {"error": str(exc)})
            except Exception:
                pass

    def _handle_transcribe(self):
        try:
            length = int(self.headers.get("Content-Length", "0"))
            # Cap at ~12 MB (~30s of 48kHz mono float32 PCM)
            if length <= 0 or length > 12 * 1024 * 1024:
                self._send_json(413, {"error": "invalid audio payload size"})
                return
            raw = self.rfile.read(length)
            sr = int(self.headers.get("X-Sample-Rate", "16000"))
            sr = max(8000, min(96000, sr))

            if stt_model is None:
                self._send_json(503, {
                    "error": stt_error or "NVIDIA Parakeet STT is still warming up",
                    "stt_loading": stt_loading,
                })
                return

            text, latency_ms = transcribe_pcm_float32(raw, sr)
            self._send_json(200, {
                "text": text,
                "latency_ms": latency_ms,
                "model": stt_model_id,
            })
        except BrokenPipeError:
            pass
        except Exception as exc:
            print(f"[Sia STT] Transcribe error: {exc}", file=sys.stderr, flush=True)
            try:
                self._send_json(500, {"error": str(exc)})
            except Exception:
                pass

    def _handle_switch_stt_model(self):
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if length <= 0 or length > 4096:
                self._send_json(400, {"error": "invalid payload"})
                return
            data = json.loads(self.rfile.read(length).decode("utf-8"))
            requested = (data.get("model") or "").strip()
            allowed = {
                "mlx-community/parakeet-tdt-0.6b-v2",
                "mlx-community/parakeet-tdt-0.6b-v3",
            }
            if requested not in allowed:
                self._send_json(400, {"error": "unsupported model"})
                return
            threading.Thread(target=load_parakeet_model, args=(requested,), daemon=True).start()
            self._send_json(202, {"status": "loading", "model": requested})
        except Exception as exc:
            self._send_json(500, {"error": str(exc)})


if __name__ == "__main__":
    server = ReusableThreadingHTTPServer(("127.0.0.1", PORT), VoiceHandler)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
