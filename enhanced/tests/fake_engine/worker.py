"""engine/worker.py와 같은 명령을 받고, 인식 대신 받은 소리의 바이트 수를 문장으로 돌려준다.

받은 줄은 <지원 폴더>/engine.jsonl에 남긴다. 소리는 녹음마다 바이트 수와 해시로 줄여 적는다.
받은 줄에 가짜 키가 있거나 로그가 1MB를 넘으면 problem 줄을 남기고, test.sh가 그 묶음을 실패로 처리한다.
같은 폴더의 표식 파일로 고장을 만든다.
  engine-fail   finish에서 오류를 내고 종료
  engine-die    표식이 생기면 바로 종료하고 표식을 지움
  engine-slow   finish의 결과를 1초 늦게 보냄
  engine-empty  인식한 말이 없는 결과
"""
import base64
import hashlib
import json
import os
from pathlib import Path
import sys
import threading
import time

root = Path(sys.argv[1])
log = open(root / "engine.jsonl", "a", encoding="utf-8", buffering=1)
key = os.environ["SAYMORE_FAKE_KEY"]


def send(**event):
    print(json.dumps(event, ensure_ascii=False), flush=True)


def record(line):
    if key in line:
        line = '{"op": "problem", "reason": "key"}\n'
    if os.fstat(log.fileno()).st_size + len(line.encode()) > 1_000_000:
        log.write('{"op": "problem", "reason": "1MB"}\n')
        os._exit(1)
    log.write(line)


def watch():
    while True:
        if (root / "engine-die").exists():
            (root / "engine-die").unlink()
            os._exit(1)
        time.sleep(0.02)


threading.Thread(target=watch, daemon=True).start()
record(json.dumps({"op": "boot", "argv": sys.argv}) + "\n")
send(installed=True)
loaded, start, size, sound, logged = False, None, 0, hashlib.sha256(), True


def record_audio():
    global logged
    if not logged:
        record(json.dumps({"op": "audio", "bytes": size, "sha256": sound.hexdigest()}) + "\n")
    logged = True


for line in sys.stdin:
    message = json.loads(line)
    op = message["op"]
    if op == "audio":
        if key in line:
            record(line)
        pcm = base64.b64decode(message["pcm"])
        size += len(pcm)
        sound.update(pcm)
        logged = False
        if start is None:  # 녹음 밖에서 온 소리도 바로 드러나게 한다
            record_audio()
        continue
    record_audio()
    record(line)
    if op in ("load", "start") and not loaded:
        loaded = True
        send(ready=True)
    if op == "start":
        start, size, sound = message, 0, hashlib.sha256()
    elif start is None:
        continue
    elif op == "finish":
        if (root / "engine-fail").exists():
            send(error="가짜 엔진 실패")
            sys.exit(1)
        if (root / "engine-slow").exists():
            time.sleep(1)
        raw = "" if (root / "engine-empty").exists() else f"유아이 로컬 {size}바이트"
        if (root / "engine-rules").exists():
            raw = f"유아이 A {size}바이트"
        text = raw
        for heard, value in start["rules"].items():  # 실제 엔진처럼 치환까지 마친 문장을 보낸다
            text = text.replace(heard, value)
        if text:
            send(text=text, frames=size // 2)
        trace = {"vad": [[0, size // 2]], "window": [0, size // 2], "context": "", "raw": raw, "output": text}
        send(done=True, trace=trace if start.get("diagnostics") and not start["meeting"] else None)
        start = None
