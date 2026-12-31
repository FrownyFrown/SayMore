"""16 kHz mono. Only Silero decisions determine which samples reach the ASR."""
from os.path import commonprefix
import re
import time
import unicodedata
from collections import deque
from context import dictation_prompt, prompt

import numpy as np
import onnxruntime as ort

RATE = 16000
FRAME = 512
PREVIEW_INTERVAL = 2.0


def normalize(s):
    return "".join(c for c in unicodedata.normalize("NFC", s).casefold() if c.isalnum())


BLOCKED = {normalize(s) for s in (
    "감사합니다", "Thank you", "다음 영상에서 만나요", "시청해 주셔서 감사합니다",
    "Thanks for watching", "구독과 좋아요 부탁드립니다",
)}


def hallucination(text, context):
    t, c = normalize(text), normalize(context)
    if not t or t in BLOCKED:
        return True
    # Protect short, intentionally spoken keywords. Detect punctuation changes,
    # partial paragraph copies and small recognition errors with character n-grams.
    if len(c) >= 8 and t == c:
        return True
    if len(c) >= 25 and (c in t or any(c[i:i+40] in t for i in range(0, len(c)-39, 12))):
        return True
    if len(t) < 20 or len(c) < 20:
        return False
    grams = [t[i:i+5] for i in range(len(t)-4)]
    return sum(g in c for g in grams) >= len(grams) * .82


def replace(text, rules):
    keys = sorted((k for k in rules if k.strip()), key=len, reverse=True)
    if not keys:
        return text
    return re.sub("|".join(map(re.escape, keys)), lambda m: rules[m[0]], text)


def clean_dictation(text):
    # Separate Korean sentences without splitting decimals, URLs or file names.
    text = re.sub(r"(?<=[가-힣])[.!?]+(?=[가-힣A-Z])", lambda m: m[0] + " ", text.strip())
    # Only collapse a loop at the end. Leave ordinary doubles and internal repeats alone.
    return re.sub(r"(?<!\w)([^.!?\n]{2,32}?[.!?]?)(?:\s*\1){2,}[.!?]?$",
                  r"\1", text).strip()


class Silero:
    def __init__(self, path):
        options = ort.SessionOptions()
        options.inter_op_num_threads = options.intra_op_num_threads = 1
        self.net = ort.InferenceSession(str(path), options, providers=["CPUExecutionProvider"])
        self.reset()

    def reset(self):
        self.state = np.zeros((2, 1, 128), dtype=np.float32)
        self.history = np.zeros(64, dtype=np.float32)

    def probability(self, frame):
        data = np.concatenate((self.history, frame))
        out, self.state = self.net.run(None, {
            "input": data[None, :], "state": self.state, "sr": np.array(RATE, np.int64)
        })
        self.history = data[-64:]
        return float(out.item())


class Session:
    def __init__(self, vad, model, parts, rules, meeting, emit, partial=None):
        self.vad, self.model, self.emit = vad, model, emit
        self.rules, self.meeting = rules, meeting
        self.context = (prompt if meeting else dictation_prompt)(parts, model._tokenizer)
        self.partial = partial if meeting else None
        self.changes = deque()
        self.reset()

    def change(self, at, parts):
        # Offset is relative to this stream, even when replaying a checkpoint.
        self.changes.append((at, parts))

    def reset(self):
        self.vad.reset()
        self.count = 0
        self.spans = []
        self.preview_after = 0
        self.previous = self.stable = ""
        self.rest = np.empty(0, np.float32)
        self.lead = deque(maxlen=5)
        self.frames = []
        self.voice = self.quiet = 0

    def push(self, samples, live_at=None):
        x = np.concatenate((self.rest, samples))
        end = len(x) // FRAME * FRAME
        for frame in x[:end].reshape(-1, FRAME):
            self.count += FRAME
            self.analyze(frame)
        self.rest = x[end:].copy()
        # Only the live edge can trigger work. PCM that arrived during inference
        # still reaches VAD and the final decoder, but never schedules a preview.
        if self.partial and live_at is not None and end and not self.quiet and self.voice >= 3:
            if self.count - self.preview_start < .55 * RATE:
                return
            if live_at >= self.preview_after and time.monotonic() - live_at < .25:
                self.preview(live_at)

    def preview(self, live_at):
        # mlx-audio streams output tokens for a fixed input, not incoming PCM.
        # Re-decode this VAD span. A single regression of an agreed prefix
        # is held for one tick; repeated corrections and finals always win.
        try:
            audio = np.concatenate(self.frames)
            raw = self.model.generate(audio, language="Korean", max_tokens=min(384, 24 + len(self.frames)),
                                      system_prompt=self.context or None).text.strip()
            text = replace(raw, self.rules).strip()
        except Exception:
            # A failed speculative decode must not drop the recording.
            return
        finally:
            self.preview_after = max(live_at + PREVIEW_INTERVAL, time.monotonic())
        if not text:
            return
        accept = text.startswith(self.stable)
        self.stable = commonprefix((self.previous, text)) if accept else ""
        self.previous = text
        if accept:
            self.partial(text, live_at)

    def analyze(self, frame):
        p = self.vad.probability(frame)
        if not self.meeting:
            # Keep one continuous waveform, including every internal pause.
            index = len(self.frames)
            self.frames.append(frame.copy())
            adjacent = self.spans and self.spans[-1][1] == index
            if p >= (.35 if adjacent else .5):
                if adjacent:
                    self.spans[-1][1] += 1
                else:
                    self.spans.append([index, index + 1])
            return
        if p >= (.35 if self.voice else .5):
            if not self.voice:
                while self.changes and self.changes[0][0] <= self.count - FRAME:
                    _, parts = self.changes.popleft()
                    self.context = prompt(parts, self.model._tokenizer)
                self.preview_start = self.count - FRAME
                self.frames.extend(self.lead)
                self.lead.clear()
            self.voice += 1
            self.quiet = 0
        elif not self.voice:
            self.lead.append(frame.copy())
            return
        else:
            self.quiet += 1
        self.frames.append(frame.copy())
        if self.quiet >= 20 or (len(self.frames) >= 300 and self.quiet >= 8) or len(self.frames) >= 600:
            self.decode()

    def decode(self):
        committed = False
        if self.voice >= 3:
            end = len(self.frames) - max(0, self.quiet - 5)
            audio = np.concatenate(self.frames[:end])

            def recognize(context):
                return self.model.generate(audio, language="Korean", max_tokens=768,
                                           system_prompt=context or None).text.strip()

            raw = recognize(self.context)
            # Retry obvious prompt leakage once, with no hint. Never retry a
            # blocked sign-off, or pass a second prompt echo to the user.
            if (self.context and self.voice * FRAME >= 2 * RATE and len(normalize(raw)) >= 20
                    and hallucination(raw, self.context)):
                raw = recognize(None)
            if not hallucination(raw, self.context):
                text = replace(raw, self.rules).strip()
                if text:
                    self.emit(text, int(self.count))
                    committed = True
            self.preview_after = max(self.preview_after, time.monotonic())
        if self.previous and not committed:
            self.partial("", None)
        self.previous = self.stable = ""
        self.frames.clear()
        self.voice = self.quiet = 0

    def finish_dictation(self):
        # Group close VAD hits for edge selection only. Isolated bursts shorter
        # than 96 ms cannot extend the ASR window or trigger a second decode.
        groups = []
        for start, end in self.spans:
            if groups and start - groups[-1][1] < 10:
                groups[-1][1] = end
                groups[-1][2] += end - start
            else:
                groups.append([start, end, end - start])
        speech = [(a, b) for a, b, hits in groups if hits >= 3]
        def sample(i):
            return min(i * FRAME, self.count)

        trace = dict(vad=[[sample(a), sample(b)] for a, b in self.spans],
                     window=[], context="", raw="", output="")
        if speech:
            # Preserve quiet initial consonants that precede the VAD onset.
            start, end = max(0, speech[0][0] - 10), speech[-1][1] + 5
            trace["window"] = [sample(start), sample(end)]
            trace["context"] = self.context
            audio = np.concatenate(self.frames[start:end])[:sample(end) - sample(start)]
            budget = min(8192, max(768, 16 * len(audio) // RATE))
            raw = self.model.generate(audio, language="Korean", max_tokens=budget,
                                      system_prompt=self.context or None).text
            trace["raw"] = raw
            text = clean_dictation(raw)
            if not hallucination(text, self.context):
                trace["output"] = replace(text, self.rules).strip()
                if trace["output"]:
                    self.emit(trace["output"], int(self.count))
        return trace

    def flush(self):
        if self.rest.size:
            self.count += self.rest.size
            self.analyze(np.pad(self.rest, (0, FRAME - len(self.rest))))
        trace = self.decode() if self.meeting else self.finish_dictation()
        self.reset()
        return trace
