import re


def norm(s):
    return re.sub(r"""[\s.,!?;:'"“”‘’…·~–—()\[\]-]""", "", s).lower()


def cer(ref, hyp):
    a, b = norm(ref), norm(hyp)
    row = list(range(len(b)+1))
    for i, c in enumerate(a):
        prev, row = row, [i+1]
        for j, d in enumerate(b):
            row.append(min(row[j]+1, prev[j+1]+1, prev[j]+(c != d)))
    return row[-1] / len(a)


if __name__ == "__main__":
    import json
    from pathlib import Path
    import sys

    case = json.loads(Path(__file__).with_name("dictation_case.json").read_text())
    reference = " ".join(case["reference"])
    print(f"baseline {cer(reference, case['observed']):.2%}")
    for path in sys.argv[1:]:
        trace = json.loads(Path(path).read_text())["recognition"]
        for key in ("raw", "output"):
            print(key, f"{cer(reference, trace[key]):.2%}")
