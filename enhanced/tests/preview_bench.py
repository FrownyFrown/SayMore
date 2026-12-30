"""Replay one meeting at microphone speed. Run with the same arguments as bench.py."""
import base64
import json
from pathlib import Path
import re
import statistics
import subprocess
import sys
import threading
import time
import wave

data = Path(sys.argv[1])
context = (data / "context.txt").read_text()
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


def cpu_seconds():
    elapsed = subprocess.check_output(["ps", "-o", "time=", "-p", str(proc.pid)], text=True)
    mins, secs = elapsed.strip().split(":")
    return 60 * int(mins) + float(secs)


def gpu_percent():
    stats = subprocess.check_output(["ioreg", "-r", "-c", "AGXAccelerator", "-d", "1"], text=True)
    return int(re.search(r'"Device Utilization %"\s*=\s*(\d+)', stats)[1])


def run(name, preview=False, paced=True):
    with wave.open(str(data / "normal" / name)) as f:
        assert (f.getframerate(), f.getsampwidth(), f.getnchannels()) == (16000, 2, 1)
        audio = f.readframes(f.getnframes())
    send(op="start", parts=[context], rules={"유아이":"UI", "에이피아이":"API"}, meeting=True)
    gpu, parts, changes, intervals = [], [], [], []
    done = threading.Event()

    def monitor():
        while not done.wait(.25):
            gpu.append(gpu_percent())

    def feed():
        for i in range(0, len(audio), 1600):
            pcm = audio[i:i+1600]
            if paced:
                time.sleep(max(0, start + (i + len(pcm))/32000 - time.monotonic()))
            stamp = {"liveAt": time.monotonic()} if preview else {}
            send(op="audio", pcm=base64.b64encode(pcm).decode(), **stamp)
        send(op="finish")

    before = cpu_seconds()
    start = time.monotonic()
    sampler = threading.Thread(target=monitor, daemon=True)
    sampler.start()
    writer = threading.Thread(target=feed, daemon=True)
    writer.start()
    last = ""
    while not (event := receive()).get("done"):
        elapsed = time.monotonic() - start
        if "text" in event:
            parts.append(event["text"])
            last = ""
        else:
            current = event["partial"]
            assert preview
            if current and last != current:
                if last:
                    intervals.append(elapsed - changes[-1])
                changes.append(elapsed)
            last = current
    end = time.monotonic()
    done.set()
    cpu = cpu_seconds() - before
    sampler.join()
    writer.join()
    if paced:
        print(name, preview, "seconds", round(end-start, 3), "CPU%", round(100*cpu/(end-start), 2),
              "GPU%", round(statistics.mean(gpu), 2), "samples", len(gpu), flush=True)
        if preview:
            print("first", round(changes[0], 3), "updates", len(changes), "intervals", len(intervals),
                  "median", round(statistics.median(intervals), 3), "mean", round(statistics.mean(intervals), 3),
                  "p90", round(statistics.quantiles(intervals, n=10)[8], 3),
                  "max", round(max(intervals), 3), flush=True)
    return parts


try:
    send(op="load")
    while not receive().get("ready"):
        pass
    run("s01.wav", paced=False)
    baseline = run("l01.wav")
    live = run("l01.wav", True)
    assert baseline and live == baseline
    print("final lines identical", len(baseline))
finally:
    proc.stdin.close()
    proc.wait()
