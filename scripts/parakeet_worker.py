#!/usr/bin/env python3
"""
Unified, isolated, killable local ASR worker for Block (Apple Silicon M4).

Supported backends (--backend):
  - gigaam_v3      : Sber GigaAM v3 e2e-rnnt (ONNX CPU, ~35ms, 0 Metal VRAM, Russian SOTA)
  - qwen3_asr_06b  : Qwen3-ASR-0.6B-8bit (MLX + hotwords, ~185ms, Russian + English tech)
  - whisper_turbo  : Whisper Large v3 Turbo (MLX, language=ru + initial_prompt)
  - whisper_small  : Whisper Small (MLX, language=ru + initial_prompt)
  - parakeet_v3    : NVIDIA Parakeet TDT 0.6B v3 (MLX Metal, 25 EU languages)

Also supports `--download <model_id>` with JSON progress streaming for Settings -> Models.
"""

import argparse
import json
import os
import select
import sys
import time
import wave
from pathlib import Path

os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")

import numpy as np

MODEL_SPECS = {
    "gigaam_v3": {
        "repo": "istupakov/gigaam-v3-onnx",
        "allow_patterns": ["config.json", "v3_e2e_rnnt_*"],
    },
    "qwen3_asr_06b": {
        "repo": "mlx-community/Qwen3-ASR-0.6B-8bit",
        "allow_patterns": None,
    },
    "whisper_turbo": {
        "repo": "mlx-community/whisper-large-v3-turbo",
        "allow_patterns": None,
    },
    "whisper_small": {
        "repo": "mlx-community/whisper-small-mlx",
        "allow_patterns": None,
    },
    "parakeet_v3": {
        "repo": "mlx-community/parakeet-tdt-0.6b-v3",
        "allow_patterns": None,
    },
}

DEFAULT_HOTWORDS = [
    "Телега", "Телеграм", "Асайд", "Браузер", "Антигравити",
    "Кодекс", "Клод", "Слак", "Спотифай", "Зум", "ЧатГПТ",
    "Сонос", "Хапп", "Вайфай", "Блютуз", "Настройки",
    "Потише", "Погромче", "Темная тема", "Светлая тема",
    "Окно влево", "Окно вправо", "Пауза", "Скриншот", "Микрофон",
]

DEFAULT_WHISPER_PROMPT = (
    "Голосовые команды и заметки macOS: " + ", ".join(DEFAULT_HOTWORDS) + "."
)


def emit(payload: dict) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def read_wav_float32(wav_path: str, target_sr: int = 16000, trim_short: bool = True) -> np.ndarray:
    with wave.open(str(wav_path), "rb") as wf:
        n_channels = wf.getnchannels()
        sampwidth = wf.getsampwidth()
        src_sr = wf.getframerate()
        n_frames = wf.getnframes()
        raw = wf.readframes(n_frames)

    if sampwidth == 2:
        pcm = np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0
    elif sampwidth == 4:
        pcm = np.frombuffer(raw, dtype=np.int32).astype(np.float32) / 2147483648.0
    else:
        raise ValueError(f"Unsupported WAV sample width: {sampwidth} bytes")

    if n_channels > 1:
        pcm = pcm.reshape(-1, n_channels).mean(axis=1)

    if src_sr != target_sr and len(pcm) > 1:
        target_len = max(1, int(round(len(pcm) * target_sr / src_sr)))
        x_old = np.linspace(0.0, 1.0, len(pcm), endpoint=False)
        x_new = np.linspace(0.0, 1.0, target_len, endpoint=False)
        pcm = np.interp(x_new, x_old, pcm).astype(np.float32)

    if len(pcm) > 0:
        peak = float(np.max(np.abs(pcm)))
        if peak > 0.004:
            if trim_short and len(pcm) <= target_sr * 10:
                active = np.abs(pcm) >= max(0.0025, peak * 0.055)
                idx = np.where(active)[0]
                if len(idx) > 0:
                    pre = int(target_sr * 0.08)
                    post = int(target_sr * 0.14)
                    lo = max(0, int(idx[0]) - pre)
                    hi = min(len(pcm), int(idx[-1]) + post)
                    pcm = pcm[lo:hi]
                    pad_l = np.zeros(int(target_sr * 0.06), dtype=np.float32)
                    pad_r = np.zeros(int(target_sr * 0.14), dtype=np.float32)
                    pcm = np.concatenate([pad_l, pcm, pad_r])
            if peak < 0.35:
                gain = min(10.0, 0.45 / peak)
                pcm = np.clip(pcm * gain, -0.98, 0.98)

    return pcm.astype(np.float32)


def split_long_audio(pcm: np.ndarray, sr: int = 16000, max_sec: float = 22.0) -> list[np.ndarray]:
    """Splits audio longer than `max_sec` at quiet energy valleys so long voice notes / media
    never exceed GigaAM-v3 or Qwen3-ASR encoder context windows."""
    max_samples = int(max_sec * sr)
    if len(pcm) <= max_samples:
        return [pcm]

    chunks: list[np.ndarray] = []
    start = 0
    min_chunk = int(12.0 * sr)
    win = int(0.16 * sr)  # 160ms energy window
    hop = int(0.04 * sr)  # 40ms step

    while start < len(pcm):
        end = min(len(pcm), start + max_samples)
        if end >= len(pcm):
            tail = pcm[start:]
            if len(tail) >= int(0.15 * sr):
                chunks.append(tail)
            break

        search_lo = min(end, start + min_chunk)
        best_cut = end
        best_energy = float("inf")
        pos = search_lo
        while pos + win <= end:
            seg = pcm[pos : pos + win]
            energy = float(np.mean(seg * seg))
            if energy < best_energy:
                best_energy = energy
                best_cut = pos + win // 2
            pos += hop

        chunks.append(pcm[start:best_cut])
        start = best_cut

    return chunks if chunks else [pcm]


def run_download(model_id: str) -> int:
    spec = MODEL_SPECS.get(model_id)
    if not spec:
        emit({"event": "error", "ok": False, "error": f"Unknown model: {model_id}"})
        return 1

    os.environ["HF_HUB_OFFLINE"] = "0"
    import fnmatch
    from huggingface_hub import HfApi, hf_hub_download
    from tqdm.std import tqdm as BaseTqdm

    repo_id = spec["repo"]
    allow = spec["allow_patterns"]
    emit({"event": "progress", "pct": 0.01, "status": "Подключаюсь к Hugging Face…"})

    try:
        api = HfApi()
        info = api.repo_info(repo_id=repo_id, files_metadata=True)

        siblings = info.siblings or []
        wanted = []
        for s in siblings:
            fname = s.rfilename
            if allow is not None and not any(fnmatch.fnmatch(fname, pat) for pat in allow):
                continue
            wanted.append((fname, int(getattr(s, "size", 0) or 0)))

        total_bytes = max(1, sum(sz for _, sz in wanted))
        done_bytes_before = 0
        last_emit = [0.0]

        for idx, (fname, fsize) in enumerate(wanted):
            base_before = done_bytes_before

            class StreamProgressTqdm(BaseTqdm):
                def display(self, msg=None, pos=None):
                    pass

                def update(self, n=1):
                    res = super().update(n)
                    now = time.monotonic()
                    if now - last_emit[0] >= 0.14 or (self.total and self.n >= self.total):
                        last_emit[0] = now
                        cur_total = min(total_bytes, base_before + int(self.n))
                        pct = min(0.99, max(0.02, cur_total / total_bytes))
                        emit({
                            "event": "progress",
                            "pct": round(pct, 4),
                            "downloaded_mb": round(cur_total / (1024 * 1024), 1),
                            "total_mb": round(total_bytes / (1024 * 1024), 1),
                            "file": fname,
                            "index": idx + 1,
                            "total_files": len(wanted),
                        })
                    return res

            emit({
                "event": "progress",
                "pct": round(min(0.98, max(0.02, done_bytes_before / total_bytes)), 4),
                "downloaded_mb": round(done_bytes_before / (1024 * 1024), 1),
                "total_mb": round(total_bytes / (1024 * 1024), 1),
                "file": fname,
                "index": idx + 1,
                "total_files": len(wanted),
            })
            hf_hub_download(repo_id=repo_id, filename=fname, tqdm_class=StreamProgressTqdm)
            done_bytes_before += fsize

        emit({
            "event": "done",
            "ok": True,
            "model": model_id,
            "total_mb": round(total_bytes / (1024 * 1024), 1),
        })
        return 0
    except Exception as e:
        emit({"event": "error", "ok": False, "error": str(e)})
        return 1


class BackendRunner:
    def __init__(self, backend: str):
        self.backend = backend
        self.model = None
        self.repo = MODEL_SPECS[backend]["repo"]

    def load_and_warmup(self) -> tuple[int, int]:
        t0 = time.perf_counter()

        if self.backend == "gigaam_v3":
            import onnx_asr
            self.model = onnx_asr.load_model("gigaam-v3-e2e-rnnt", providers=["CPUExecutionProvider"])
            load_ms = int((time.perf_counter() - t0) * 1000)
            tw = time.perf_counter()
            _ = self.model.recognize(np.zeros(8000, dtype=np.float32), sample_rate=16000)
            return load_ms, int((time.perf_counter() - tw) * 1000)

        if self.backend == "qwen3_asr_06b":
            from mlx_audio.stt import load
            self.model = load(self.repo)
            load_ms = int((time.perf_counter() - t0) * 1000)
            tw = time.perf_counter()
            try:
                _ = self.model.generate(np.zeros(8000, dtype=np.float32), language="Russian", hotwords=DEFAULT_HOTWORDS)
            except Exception:
                pass
            return load_ms, int((time.perf_counter() - tw) * 1000)

        if self.backend in ("whisper_turbo", "whisper_small"):
            import mlx_whisper
            self.model = mlx_whisper
            load_ms = int((time.perf_counter() - t0) * 1000)
            tw = time.perf_counter()
            _ = mlx_whisper.transcribe(
                np.zeros(8000, dtype=np.float32),
                path_or_hf_repo=self.repo,
                language="ru",
                initial_prompt=DEFAULT_WHISPER_PROMPT,
                condition_on_previous_text=False,
                temperature=0.0,
            )
            return load_ms, int((time.perf_counter() - tw) * 1000)

        if self.backend == "parakeet_v3":
            import mlx.core as mx
            import parakeet_mlx
            import parakeet_mlx.audio as pm_audio
            import parakeet_mlx.parakeet as pm_parakeet

            def load_wav_no_ffmpeg(filename: Path, sampling_rate: int, dtype: mx.Dtype = mx.bfloat16) -> mx.array:
                if str(filename) == "__warmup__":
                    return mx.zeros((int(sampling_rate * 0.5),), dtype=mx.float32)
                pcm = read_wav_float32(str(filename), target_sr=sampling_rate, trim_short=True)
                return mx.array(pcm, dtype=mx.float32)

            pm_audio.load_audio = load_wav_no_ffmpeg
            pm_parakeet.load_audio = load_wav_no_ffmpeg
            self.model = parakeet_mlx.from_pretrained(self.repo)
            load_ms = int((time.perf_counter() - t0) * 1000)
            tw = time.perf_counter()
            try:
                _ = self.model.transcribe("__warmup__")
            except Exception:
                pass
            return load_ms, int((time.perf_counter() - tw) * 1000)

        raise ValueError(f"Unsupported backend: {self.backend}")

    def transcribe(self, wav_path: str, hotwords: list[str] | None = None) -> str:
        if self.backend == "gigaam_v3":
            pcm = read_wav_float32(wav_path, target_sr=16000, trim_short=True)
            parts = []
            for chunk in split_long_audio(pcm, sr=16000, max_sec=22.0):
                txt = (self.model.recognize(chunk, sample_rate=16000) or "").strip()
                if txt:
                    parts.append(txt)
            return " ".join(parts).strip()

        if self.backend == "qwen3_asr_06b":
            pcm = read_wav_float32(wav_path, target_sr=16000, trim_short=True)
            hw = hotwords if hotwords else DEFAULT_HOTWORDS
            parts = []
            for chunk in split_long_audio(pcm, sr=16000, max_sec=24.0):
                res = self.model.generate(chunk, language="Russian", hotwords=hw)
                txt = (getattr(res, "text", str(res)) or "").strip()
                if txt:
                    parts.append(txt)
            return " ".join(parts).strip()

        if self.backend in ("whisper_turbo", "whisper_small"):
            pcm = read_wav_float32(wav_path, target_sr=16000, trim_short=True)
            prompt = ("Голосовые команды и заметки macOS: " + ", ".join(hotwords[:45]) + ".") if hotwords else DEFAULT_WHISPER_PROMPT
            res = self.model.transcribe(
                pcm,
                path_or_hf_repo=self.repo,
                language="ru",
                initial_prompt=prompt,
                condition_on_previous_text=False,
                temperature=0.0,
            )
            return (res.get("text", "") if isinstance(res, dict) else str(res)).strip()

        if self.backend == "parakeet_v3":
            res = self.model.transcribe(wav_path)
            return (res.text or "").strip()

        raise ValueError(f"Unsupported backend: {self.backend}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--backend", default="gigaam_v3", choices=list(MODEL_SPECS.keys()))
    parser.add_argument("--idle-ttl", type=float, default=600.0)
    parser.add_argument("--oneshot", default="")
    parser.add_argument("--download", default="")
    args = parser.parse_args()

    if args.download:
        return run_download(args.download)

    os.environ.setdefault("HF_HUB_OFFLINE", "1")
    runner = BackendRunner(args.backend)
    try:
        load_ms, warmup_ms = runner.load_and_warmup()
    except Exception as e:
        emit({"event": "error", "ok": False, "error": f"Failed to load {args.backend}: {e}"})
        return 1

    if args.oneshot:
        t1 = time.perf_counter()
        text = runner.transcribe(args.oneshot)
        emit({
            "ok": True,
            "backend": args.backend,
            "text": text,
            "load_ms": load_ms,
            "elapsed_ms": int((time.perf_counter() - t1) * 1000),
        })
        return 0

    emit({"event": "ready", "backend": args.backend, "model": runner.repo, "load_ms": load_ms, "warmup_ms": warmup_ms})
    last_activity = time.monotonic()

    while True:
        remaining = args.idle_ttl - (time.monotonic() - last_activity)
        if remaining <= 0:
            emit({"event": "idle_exit", "reason": "ttl_reclaim"})
            break

        ready, _, _ = select.select([sys.stdin], [], [], min(1.0, remaining))
        if not ready:
            continue

        line = sys.stdin.readline()
        if not line:
            break

        line = line.strip()
        if not line:
            continue

        last_activity = time.monotonic()
        req_id = ""
        try:
            req = json.loads(line)
            req_id = str(req.get("id", ""))
            if req.get("cmd") == "shutdown":
                emit({"id": req_id, "ok": True, "event": "shutdown"})
                break

            wav_path = req.get("wav_path", "")
            if not wav_path or not os.path.exists(wav_path):
                emit({"id": req_id, "ok": False, "error": f"WAV not found: {wav_path}"})
                continue

            hotwords = req.get("hotwords")
            t1 = time.perf_counter()
            text = runner.transcribe(wav_path, hotwords=hotwords if isinstance(hotwords, list) else None)
            emit({
                "id": req_id,
                "ok": True,
                "backend": args.backend,
                "text": text,
                "elapsed_ms": int((time.perf_counter() - t1) * 1000),
            })
        except Exception as e:
            emit({"id": req_id, "ok": False, "error": str(e)})

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
