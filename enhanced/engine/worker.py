"""Ordered JSON lines. A process owns at most one model and no recording files."""
import base64
import contextlib
import json
from pathlib import Path
import sys
import signal

from download import ASR, install


def send(**event):
    print(json.dumps(event, ensure_ascii=False), file=sys.__stdout__, flush=True)


class Worker:
    session = model = None

    def __init__(self, root):
        self.root = root
        install(root, lambda f: send(progress=f))
        send(installed=True)

    def load(self):
        if self.model is not None:
            return
        send(status="Qwen3-ASR · Silero 로딩 중…")
        from pipeline import Silero
        from mlx_audio.stt.utils import load_model
        self.vad = Silero(self.root / "silero.onnx")
        self.model = load_model(str(self.root / ASR))
        # Clean up Python resources on an interrupted stream.
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
        send(ready=True)

    def handle(self, msg):
        op = msg["op"]
        if op == "load":
            self.load()
        elif op == "start":
            self.load()
            from pipeline import Session
            self.diagnostics = msg.get("diagnostics", False) and not msg["meeting"]
            self.session = Session(self.vad, self.model, msg["parts"], msg["rules"],
                                   msg["meeting"], lambda text, n: send(text=text, frames=n),
                                   lambda text, at: send(partial=text, liveAt=at))
        elif self.session is None:
            return
        elif op == "context":
            self.session.change(msg["at"], msg["parts"])
        elif op == "audio":
            import numpy as np
            samples = np.frombuffer(base64.b64decode(msg["pcm"]), dtype="<i2")
            self.session.push(samples.astype(np.float32) / 32768, msg.get("liveAt"))
        elif op in ("finish", "cancel"):
            trace = self.session.flush() if op == "finish" else None
            self.session = None
            send(done=True, trace=trace if self.diagnostics else None)


def main():
    try:
        worker = Worker(Path(sys.argv[1]))
        for line in sys.stdin:
            worker.handle(json.loads(line))
    except Exception as exc:
        send(error=f"설치·인식 실패 ({type(exc).__name__}) · 연결과 디스크 공간을 확인하세요.")
        sys.exit(1)


if __name__ == "__main__":
    with contextlib.redirect_stdout(sys.stderr):
        main()
