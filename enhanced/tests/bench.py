"""Drive the actual JSONL worker, including audio transfer, filtering and segmentation."""
import base64
import json
from pathlib import Path
import statistics
import subprocess
import sys
import time
import wave

from metrics import cer

data = Path(sys.argv[1])
context = (data / "context.txt").read_text()
refs = json.loads((data / "ref.json").read_text())
worker = Path(__file__).resolve().parents[1] / "engine/worker.py"
proc = subprocess.Popen([sys.executable, "-u", worker, sys.argv[2]],
                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)


def send(**kw):
    proc.stdin.write(json.dumps(kw) + "\n")
    proc.stdin.flush()


def receive():
    event = json.loads(proc.stdout.readline())
    assert "error" not in event, event
    return event


def run(path, meeting=False, preview=False):
    with wave.open(str(path)) as f:
        assert (f.getframerate(), f.getsampwidth(), f.getnchannels()) == (16000, 2, 1)
        audio = f.readframes(f.getnframes())
    t = time.perf_counter()
    send(op="start", parts=[context], rules={"유아이":"UI", "에이피아이":"API"}, meeting=meeting)
    for i in range(0, len(audio), 4096):
        live = {"liveAt": time.monotonic()} if preview else {}
        send(op="audio", pcm=base64.b64encode(audio[i:i+4096]).decode(), **live)
    send(op="finish")
    parts, partials = [], 0
    while not (event := receive()).get("done"):
        if "partial" in event:
            assert preview and meeting
            partials += bool(event["partial"])
        else:
            parts.append(event["text"])
    sec = time.perf_counter() - t
    return " ".join(parts), sec, partials



try:
    send(op="load")
    while not receive().get("ready"):
        pass
    print("warmup", run(data / "normal/s01.wav")[1])
    for name in ("silence5", "keyboard5", "breath5"):
        hyp, sec, _ = run(data / f"halluc/{name}.wav")
        print(name, len(hyp), round(sec, 3))
        assert not hyp
    for kind in ("short", "long"):
        for speed in ("normal", "fast", "noisy"):
            rows = []
            for item in refs:
                path = data / speed / (item["id"] + ".wav")
                if item["type"] == kind and path.exists():
                    hyp, sec, _ = run(path, kind == "long")
                    row = (cer(item["text"], hyp), sec)
                    if kind == "long" and "--preview" in sys.argv:
                        # Unpaced transfer tests final equality under backpressure.
                        live, _, count = run(path, True, True)
                        assert live == hyp, path
                        row += (count,)
                    rows.append(row)
            if rows:
                metrics = [round(statistics.mean(v), 5) for v in zip(*rows)]
                print(kind, speed, len(rows), *metrics[:2], flush=True)
                if len(metrics) == 3:
                    print("matching finals, mean previews", metrics[2], flush=True)
                    assert metrics[2] > 0
finally:
    proc.stdin.close()
    proc.wait()
