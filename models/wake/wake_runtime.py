#!/usr/bin/env python3
"""Zaiyi CarOS —— 「Hey Zinnia」语音唤醒运行时

从原 HeyZinnia 工程的检测管线精简而来（同一模型、同一套特征与滑窗逻辑），
只保留唤醒检测本身：不合成回复、不做语种识别，唤醒后由桌面弹提示。

与桌面进程的协议（stdout，一行一条）：
    READY             模型加载完成，开始监听
    WAKE <prob>       检测到唤醒词（prob 为 0~1 置信度）
    ERROR <reason>    依赖缺失 / 麦克风不可用（进程随后退出）

用法：
    python3 wake_runtime.py --model-dir <models> [--threshold 0.5]
    python3 wake_runtime.py --model-dir <models> --selftest some.wav

依赖：numpy、onnxruntime；实时监听还需要 sounddevice（见 requirements.txt）。
"""
import argparse
import sys
import time
from pathlib import Path

try:
    import numpy as np
except Exception as exc:  # pragma: no cover - 依赖缺失时如实上报
    print(f"ERROR missing numpy: {exc}", flush=True)
    sys.exit(2)

SR = 16000
WIN_SEC = 2.0
WIN_LEN = int(SR * WIN_SEC)
N_FFT = 512
HOP = 160          # 10ms
N_MELS = 41
TOP_DB = 80.0
SILENCE_RMS = 0.0015
STEP_SEC = 0.2     # 滑窗步长
COOLDOWN_SEC = 3.0


# ── 特征：与训练一致的 log-mel（torchaudio MelSpectrogram 参数）────────
def _mel_filterbank():
    """按 torchaudio.transforms.MelSpectrogram(norm=None, mel_scale='htk') 生成。"""
    f_min, f_max = 0.0, SR / 2.0

    def hz_to_mel(f):
        return 2595.0 * np.log10(1.0 + f / 700.0)

    def mel_to_hz(m):
        return 700.0 * (10.0 ** (m / 2595.0) - 1.0)

    mel_pts = np.linspace(hz_to_mel(f_min), hz_to_mel(f_max), N_MELS + 2)
    hz_pts = mel_to_hz(mel_pts)
    fdiff = np.diff(hz_pts)
    freqs = np.fft.rfftfreq(N_FFT, 1.0 / SR)
    ramps = hz_pts[:, None] - freqs[None, :]
    lower = -ramps[:-2] / fdiff[:-1, None]
    upper = ramps[2:] / fdiff[1:, None]
    return np.maximum(0.0, np.minimum(lower, upper)).astype(np.float32)


class MelFbank:
    def __init__(self):
        self.fb = _mel_filterbank()
        # torch.hann_window(n_fft)（periodic=True）
        self.window = np.hanning(N_FFT + 1)[:-1].astype(np.float32)

    def __call__(self, wav):
        x = np.asarray(wav, dtype=np.float32)
        pad = N_FFT // 2
        x = np.pad(x, (pad, pad), mode="reflect")
        frames = np.lib.stride_tricks.sliding_window_view(x, N_FFT)[::HOP]
        mag = np.abs(np.fft.rfft(frames * self.window, axis=1))
        mel = self.fb @ (mag ** 2).T                     # (n_mels, T)
        db = 10.0 * np.log10(np.maximum(mel, 1e-10))
        db = np.maximum(db, db.max() - TOP_DB)           # AmplitudeToDB(top_db)
        return (db + TOP_DB) / TOP_DB                    # 归一化到 0~1


# ── 检测器 ───────────────────────────────────────────────────────────
class WakeDetector:
    def __init__(self, model_dir: Path):
        try:
            import onnxruntime as ort
        except Exception as exc:
            print(f"ERROR missing onnxruntime: {exc}", flush=True)
            raise SystemExit(2)

        model = Path(model_dir) / "tc_resnet8_wakeword.onnx"
        if not model.exists():
            print(f"ERROR model not found: {model}", flush=True)
            raise SystemExit(2)

        self.sess = ort.InferenceSession(str(model), providers=["CPUExecutionProvider"])
        self.input_name = self.sess.get_inputs()[0].name
        self.fb = MelFbank()

    def prob(self, wav):
        if len(wav) >= WIN_LEN:
            wav = wav[:WIN_LEN]
        else:
            wav = np.pad(wav, (0, WIN_LEN - len(wav)))
        x = self.fb(wav)[None, None].astype(np.float32)   # (1, 1, 41, T)
        logits = self.sess.run(None, {self.input_name: x})[0][0]
        e = np.exp(logits - logits.max())
        return float(e[1] / e.sum())


# ── 实时监听 ─────────────────────────────────────────────────────────
def run_live(det: WakeDetector, threshold: float):
    try:
        import sounddevice as sd
    except Exception as exc:
        print(f"ERROR missing sounddevice: {exc}", flush=True)
        raise SystemExit(2)

    step = int(STEP_SEC * SR)
    blocks = []

    def callback(indata, frames, time_info, status):
        blocks.append(indata[:, 0].copy())

    try:
        stream = sd.InputStream(samplerate=SR, blocksize=step, dtype="float32",
                                channels=1, callback=callback)
    except Exception as exc:
        print(f"ERROR audio input unavailable: {exc}", flush=True)
        raise SystemExit(2)

    ring = np.zeros(WIN_LEN, dtype=np.float32)
    cool_until = 0.0
    with stream:
        print("READY", flush=True)
        while True:
            time.sleep(STEP_SEC)
            if not blocks:
                continue
            new = np.concatenate(blocks)
            blocks.clear()
            ring = np.concatenate((ring, new))[-WIN_LEN:]
            if float(np.sqrt(np.mean(ring ** 2))) < SILENCE_RMS:
                continue
            if time.time() < cool_until:
                continue
            p = det.prob(ring)
            if p >= threshold:
                print(f"WAKE {p:.3f}", flush=True)
                cool_until = time.time() + COOLDOWN_SEC


# ── 离线自测（无麦克风环境用）────────────────────────────────────────
def run_selftest(det: WakeDetector, threshold: float, wav_path: str) -> int:
    import wave

    with wave.open(wav_path, "rb") as wf:
        if wf.getframerate() != SR or wf.getnchannels() != 1 or wf.getsampwidth() != 2:
            print("ERROR selftest wav must be 16kHz mono 16-bit", flush=True)
            return 2
        raw = wf.readframes(wf.getnframes())
    wav = np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0
    step = max(1, int(STEP_SEC * SR))
    total = max(len(wav), WIN_LEN)
    best = 0.0
    for start in range(0, total - WIN_LEN + 1, step):
        window = wav[start:start + WIN_LEN]
        if len(window) < WIN_LEN:
            window = np.pad(window, (0, WIN_LEN - len(window)))
        best = max(best, det.prob(window))
    print(f"PROB {best:.3f}", flush=True)
    if best >= threshold:
        print(f"WAKE {best:.3f}", flush=True)
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Zaiyi CarOS 语音唤醒运行时")
    parser.add_argument("--model-dir", type=Path,
                        default=Path(__file__).resolve().parent.parent)
    parser.add_argument("--threshold", type=float, default=0.5)
    parser.add_argument("--selftest", type=str, default=None,
                        help="离线自测：对单个 16k 单声道 wav 推理")
    args = parser.parse_args()

    det = WakeDetector(args.model_dir)
    if args.selftest:
        return run_selftest(det, args.threshold, args.selftest)
    run_live(det, args.threshold)
    return 0


if __name__ == "__main__":
    sys.exit(main())
