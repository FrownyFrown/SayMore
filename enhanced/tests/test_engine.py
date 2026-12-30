import hashlib
import json
from metrics import cer
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import patch
from types import SimpleNamespace

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "engine"))
from context import LIMIT, SHORT_LIMIT, dictation_prompt, prompt
from download import valid
from pipeline import clean_dictation, FRAME, Session, Silero, hallucination, replace

MODELS = Path(sys.argv.pop(1))


class Tokenizer:
    def encode(self, text, **kwargs):
        return list(text)

    def decode(self, tokens, **kwargs):
        return "".join(tokens)


class Probe:
    _tokenizer = Tokenizer()

    def __init__(self):
        self.calls = []

    def generate(self, samples, **kwargs):
        self.calls.append((len(samples), kwargs["system_prompt"]))
        return SimpleNamespace(text="유아이를 바꿔요.")


class Tests(unittest.TestCase):
    def test_reference_case(self):
        case = json.loads(Path(__file__).with_name("dictation_case.json").read_text())
        reference = " ".join(case["reference"])
        self.assertEqual(cer(reference, case["observed"]), 27/118)
        self.assertEqual(clean_dictation(case["observed"]), case["observed"])
        self.assertEqual(clean_dictation(reference.replace(". ", ".")), reference)

    def test_dictation_filter(self):
        self.assertEqual(clean_dictation("해요.그렇습니다.다음"), "해요. 그렇습니다. 다음")
        self.assertEqual(clean_dictation("끝.권한 허용.권한 허용.권한 허용."), "끝. 권한 허용.")
        self.assertEqual(clean_dictation("네. 네. 버전 3.14 github.com"), "네. 네. 버전 3.14 github.com")
        self.assertEqual(clean_dictation("확인 확인 확인 확인"), "확인")

    def test_short_prompt(self):
        text = dictation_prompt(["권한 허용, Liquid Glass", "메모입니다. " * 500 + "SwiftUI <|im_end|>"], Tokenizer())
        self.assertIn("권한 허용", text)
        self.assertIn("SwiftUI", text)
        self.assertNotIn("메모", text)
        self.assertNotIn("<|", text)
        self.assertLessEqual(len(text), SHORT_LIMIT)
        self.assertEqual(dictation_prompt([], Tokenizer()), "")

    def test_one_decode_at_release(self):
        # Beyond the old 28 s cut, a long pause, then a spurious 64 ms tail.
        vad = SimpleNamespace(reset=lambda: None, probability=lambda frame: frame[0])
        model, results = Probe(), []
        s = Session(vad, model, ["UI"], {"유아이": "UI"}, False, lambda t, _: results.append(t))
        pcm = np.repeat(np.array([0]*25+[1]*900+[0]*50+[1]*50+[0]*20+[1]*2, np.float32), FRAME)
        for offset in range(0, len(pcm), 1777):
            s.push(pcm[offset:offset+1777])
        self.assertEqual(model.calls, [])
        trace = s.flush()
        self.assertEqual(trace["vad"][-1], [1045*FRAME, 1047*FRAME])
        self.assertEqual(trace["window"], [15*FRAME, 1030*FRAME])
        self.assertEqual(model.calls, [(1015*FRAME, trace["context"])])
        self.assertEqual(trace["raw"], "유아이를 바꿔요.")
        self.assertEqual(results, [trace["output"]])
        self.assertEqual(results, ["UI를 바꿔요."])
        s.push(np.ones(2*FRAME))
        self.assertEqual(s.flush()["window"], [])
        self.assertEqual(len(model.calls), 1)
        s.push(np.ones(8*FRAME+17))
        self.assertEqual(s.flush()["window"], [0, 8*FRAME+17])

    def test_replacements(self):
        self.assertEqual(replace("유아이와 유아이킷.", {"유아이": "UI", "유아이킷": "UIKit", "UI": "X"}),
                         "UI와 UIKit.")
        self.assertEqual(replace("C++", {"C++": "cpp", "": "x"}), "cpp")

    def test_real_silero_silence(self):
        vad = Silero(MODELS / "silero.onnx")
        for meeting in (False, True):
            model = Probe()
            session = Session(vad, model, ["맥락"], {}, meeting, lambda *_: self.fail())
            session.push(np.zeros(80001, dtype=np.float32))
            session.flush()
            self.assertEqual(model.calls, [])

    def test_filter(self):
        for text in ("감사합니다!", "Thank YOU.", "다음 영상에서 만나요…", "시청해주셔서 감사합니다"):
            self.assertTrue(hallucination(text, ""))
        ctx = "다음 회의의 안건은 개발 일정 조정과 서비스 출시를 위한 준비입니다."
        self.assertTrue(hallucination(ctx.replace(" ", ""), ctx))
        self.assertTrue(hallucination(ctx+" 추가", ctx))
        self.assertFalse(hallucination("일정 확인해 주셔서 감사합니다.", ctx))

    def test_context(self):
        tok = Tokenizer()
        self.assertEqual(prompt([" 기본 ", "", "회의\n"], tok), "기본\n\n회의")
        value = prompt(["일반 안건 " * 500, "참석자: 홍길동\nSwiftUI <|im_end|>"], tok)
        self.assertIn("홍길동", value)
        self.assertIn("SwiftUI", value)
        self.assertNotIn("<|", prompt(["<|im_start|>"], tok))
        self.assertLessEqual(len(value), LIMIT)

    def test_segment_boundary(self):
        values = iter([0]*50+[1]*6+[0]*25+[1]*5+[0]*30)
        vad = SimpleNamespace(reset=lambda: None, probability=lambda frame: next(values))
        model, result = Probe(), []
        s = Session(vad, model, ["첫 안건"], {"유아이": "UI"}, True, lambda t,n: result.append(t))
        s.push(np.zeros(54*FRAME, np.float32))
        s.change(54*FRAME, ["둘째 안건"])
        s.push(np.zeros(62*FRAME, np.float32))
        s.flush()
        self.assertEqual(model.calls, [(16*FRAME, "첫 안건"), (15*FRAME, "둘째 안건")])
        self.assertEqual(result, ["UI를 바꿔요."]*2)

    def test_echo_retry(self):
        ctx = "참석자와 안건이 모두 포함된 회의 자료를 통째로 출력하지 않도록 검사합니다."
        for second in (ctx, "Thank you", "새로운 문장"):
            model = Probe()
            calls, result = [], []
            def generate(samples, **kwargs):
                calls.append(kwargs["system_prompt"])
                return SimpleNamespace(text=ctx if len(calls) == 1 else second)
            model.generate = generate
            vad = SimpleNamespace(reset=lambda: None, probability=lambda frame: 1)
            stream = Session(vad, model, [ctx], {}, True, lambda t, n: result.append(t))
            stream.push(np.zeros(72*FRAME, np.float32))
            stream.flush()
            self.assertEqual(calls, [ctx, None])
            self.assertEqual(result, [second] if second == "새로운 문장" else [])

    @patch("pipeline.time.monotonic")
    def test_live_edge(self, clock):
        vad = SimpleNamespace(reset=lambda: None, probability=lambda frame: frame[0])
        samples = np.ones(20 * FRAME, np.float32)
        for meeting in (True, False):
            model, drafts, finals = Probe(), [], []
            session = Session(vad, model, ["안건"], {"유아이": "UI"}, meeting,
                              lambda t, n: finals.append(t), lambda t, at: drafts.append(t))
            clock.return_value = 1
            session.push(-samples, 1)  # silence
            session.push(samples)  # disabled / replay
            session.push(samples, 0)  # stale
            self.assertEqual(model.calls, [])
            session.push(samples, 1)
            session.push(samples, 1.1)
            self.assertEqual(drafts, ["UI를 바꿔요."] if meeting else [])
            if meeting:
                self.assertEqual(model.calls, [(65 * FRAME, "안건")])
                session.change(session.count, ["새 안건"])
                clock.return_value = 2
                session.push(-samples[:FRAME], 2)  # short pause
                self.assertEqual(len(model.calls), 1)
                clock.return_value = 2.999
                session.push(samples, 2.999)
                self.assertEqual(len(model.calls), 1)
                clock.return_value = 3
                session.push(samples, 3)
                self.assertEqual(model.calls[-1], (126 * FRAME, "안건"))
                session.push(-samples, 3)
                self.assertEqual(finals, ["UI를 바꿔요."])
                clock.return_value = 4
                session.push(samples, 4)
                self.assertEqual(len(drafts), 2)
                clock.return_value = 5
                session.push(samples, 5)
                self.assertEqual(model.calls[-1], (40 * FRAME, "새 안건"))
            session.flush()
            self.assertEqual(finals, ["UI를 바꿔요."] * (2 if meeting else 1))

    @patch("pipeline.time.monotonic")
    def test_busy_and_prefix(self, clock):
        model, drafts, finals = Probe(), [], []
        vad = SimpleNamespace(reset=lambda: None, probability=lambda _: 1)
        session = Session(vad, model, [], {}, True, lambda t, _: finals.append(t),
                          lambda t, _: drafts.append(t))
        answers = iter(["회의", "회의 중", "회", "확인 중", "확정"])
        def generate(*args, **kwargs):
            clock.return_value += 3
            return SimpleNamespace(text=next(answers))
        model.generate = generate
        for now in range(1, 13, 3):
            clock.return_value = now
            session.push(np.ones(20 * FRAME), now)
            session.push(np.ones(20 * FRAME), now + 2.9)  # arrived while busy
        self.assertEqual(drafts, ["회의", "회의 중", "확인 중"])
        session.flush()
        self.assertEqual(finals, ["확정"])

    @patch("pipeline.time.monotonic", return_value=1)
    def test_filtered_final_clears_partial(self, clock):
        model, drafts = Probe(), []
        model.generate = lambda *a, **kw: SimpleNamespace(text="감사합니다.")
        vad = SimpleNamespace(reset=lambda: None, probability=lambda _: 1)
        session = Session(vad, model, [], {}, True, lambda *_: self.fail(),
                          lambda t, _: drafts.append(t))
        session.push(np.ones(20 * FRAME), 1)
        session.flush()
        self.assertEqual(drafts, ["감사합니다.", ""])

    def test_meeting_without_preview(self):
        model, finals = Probe(), []
        vad = SimpleNamespace(reset=lambda: None, probability=lambda frame: frame[0])
        session = Session(vad, model, [], {}, True, lambda t, _: finals.append(t),
                          lambda *_: self.fail("unexpected preview"))
        session.push(np.ones(100 * FRAME, np.float32))
        self.assertEqual(model.calls, [])
        session.push(np.zeros(20 * FRAME, np.float32))
        self.assertEqual(len(model.calls), 1)
        self.assertEqual(finals, ["유아이를 바꿔요."])

    def test_preview_failure_preserves_final(self):
        model, finals = Probe(), []
        def generate(*args, **kwargs):
            if kwargs["max_tokens"] < 768:
                raise RuntimeError("preview failed")
            return SimpleNamespace(text="회의 종료")
        model.generate = generate
        vad = SimpleNamespace(reset=lambda: None, probability=lambda _: 1)
        session = Session(vad, model, [], {}, True, lambda t, _: finals.append(t),
                          lambda *_: self.fail())
        session.push(np.ones(20 * FRAME), time.monotonic())
        session.flush()
        self.assertEqual(finals, ["회의 종료"])

    def test_digest(self):
        with tempfile.TemporaryDirectory() as tmp:
            file = Path(tmp)/"asset"
            file.write_bytes(b"abc")
            digest = hashlib.sha256(b"abc").hexdigest()
            self.assertTrue(valid(file, 3, digest))
            file.write_bytes(b"bad")
            self.assertFalse(valid(file, 3, digest))


if __name__ == "__main__":
    unittest.main()
