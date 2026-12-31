"""Budget the system prompt independently of the audio and output tokens."""
import re

# Conservative latency budget within the model's 65536-position window.
LIMIT = 1024
NAMES = re.compile(
    r"(?:참석자?|발표자|담당자|프로젝트|회사|이름)\s*[:：]\s*([^\n;]{1,160})"
    r"|[가-힣]{2,6}(?=\s*(?:님|대표|팀장|교수|매니저|선생님))"
    r"|[「“\[]([^」”\]\n]{2,36})[」”\]]"
)
TERM = re.compile(r"[A-Za-z][A-Za-z0-9_+.#/-]{1,60}")


def keywords(text):
    names = (m[1] or m[2] or m[0] for m in NAMES.finditer(text))
    terms = list(dict.fromkeys(TERM.findall(text)))
    proper = [t for t in terms if not t.islower()]
    return ", ".join(dict.fromkeys([*names, *proper, *terms]))


def prompt(parts, tokenizer):
    text = "\n\n".join(p.strip() for p in parts if p.strip()).replace("<|", "＜|")

    def encode(value):
        return tokenizer.encode(value, add_special_tokens=False)

    def prefix(value, limit):
        ids = encode(value)
        if len(ids) <= limit:
            return value
        return tokenizer.decode(ids[:limit], skip_special_tokens=True).rstrip("\ufffd")

    if len(encode(text)) <= LIMIT:
        return text
    key = prefix(keywords(text), LIMIT // 3)
    enriched = ("키워드: " + key + "\n\n" if key else "") + text
    result = prefix(enriched, LIMIT)
    while len(encode(result)) > LIMIT:
        result = result[:-1]
    return result


SHORT_LIMIT = 72


def dictation_prompt(parts, tokenizer):
    """The first part is 키워드.txt. Never inject paragraphs from meeting notes."""
    terms = []
    if parts:
        for line in parts[0].splitlines():
            if re.search(r"[.!?](?:\s|$)", line):
                continue
            for entry in re.split(r"[,;]", line):
                if len(entry.split()) <= 5:
                    terms.append(entry.strip())
    terms.extend(keywords("\n".join(parts)).split(", "))
    result = ""
    for word in dict.fromkeys(terms):
        word = word.strip()
        if not word or "<|" in word or len(word) > 36:
            continue
        candidate = f"{result}, {word}" if result else word
        if len(tokenizer.encode(candidate, add_special_tokens=False)) > SHORT_LIMIT:
            break
        result = candidate
    # A brief topic can disambiguate names when the keyword file is prose.
    # Reserve space for keywords first. Never take prose from selected notes.
    if parts and result:
        topic = re.match(r"[^.!?\n]{12,60}[.!?](?=\s|$)", parts[0].strip())
        if topic and "<|" not in topic[0] and topic[0] not in result:
            candidate = f"{topic[0]} 키워드: {result}"
            if len(tokenizer.encode(candidate, add_special_tokens=False)) <= SHORT_LIMIT:
                return candidate
    return result
