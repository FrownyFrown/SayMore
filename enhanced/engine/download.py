"""Pinned public model snapshots. No hub credentials, local audio or text in requests."""
import hashlib
import json
import os
from pathlib import Path
from tempfile import NamedTemporaryFile

import requests

ASR = "Qwen3-ASR-0.6B-8bit"
REVISION = "89e96d92ba34aca20b3e29fb10cc284097d1219f"
SILERO = "https://raw.githubusercontent.com/snakers4/silero-vad/v6.2/src/silero_vad/data/silero_vad.onnx"
MANIFEST = json.loads(Path(__file__).with_name("models.json").read_text())


def valid(path, size, digest):
    if not path.is_file() or path.stat().st_size != size:
        return False
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest() == digest


def install(root, report):
    total = sum(size for size, _ in MANIFEST.values())
    done = 0
    report(0)
    for name, (size, digest) in MANIFEST.items():
        path = root / name
        if not valid(path, size, digest):
            url = SILERO if name == "silero.onnx" else (
                f"https://huggingface.co/mlx-community/{ASR}/resolve/{REVISION}/{path.name}"
            )
            path.parent.mkdir(parents=True, exist_ok=True)
            with NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
                try:
                    h = hashlib.sha256()
                    with requests.get(url, stream=True, timeout=(15, 90)) as r:
                        r.raise_for_status()
                        for chunk in r.iter_content(1024 * 512):
                            tmp.write(chunk)
                            h.update(chunk)
                            if tmp.tell() > size:
                                raise ValueError(f"Invalid size: {name}")
                            report((done + tmp.tell()) / total)
                    if tmp.tell() != size or h.hexdigest() != digest:
                        raise ValueError(f"SHA-256 mismatch: {name}")
                    tmp.close()
                    os.replace(tmp.name, path)
                finally:
                    Path(tmp.name).unlink(missing_ok=True)
        done += size
        report(done / total)
