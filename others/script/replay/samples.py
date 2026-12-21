"""Replay sets from UD Chinese GSDSimp, conversation text or a local Rime export."""
import argparse
import hashlib
import json
from collections import Counter, defaultdict
import re
from pathlib import Path
from zipfile import ZipFile

from pypinyin import lazy_pinyin


def han(s):
    return re.fullmatch(r"[一-龥]+", s) is not None


def public_items(path):
    for line in path.read_text().splitlines():
        if line.startswith("# text = "):
            for text in re.findall(r"[一-龥]+", line[9:]):
                if 5 <= len(text) <= 12:
                    yield text, lazy_pinyin(text)
        elif line and line[0].isdigit():
            text = line.split("\t")[1]
            if han(text) and len(text) <= 4:
                yield text, lazy_pinyin(text)


def personal_items(path):
    for line in path.read_text().splitlines():
        fields = line.split("\t")
        if len(fields) == 3 and han(fields[0]) and int(fields[2]) > 0:
            yield fields[0], fields[1].split()


def utterances(path):
    if path.suffix == ".zip":  # CrossWOZ
        with ZipFile(path) as archive:
            data = json.loads(archive.read(path.stem))
        for dialog in data.values():
            for message in dialog["messages"]:
                yield message["content"]
    else:  # simplified Tatoeba cmn, one sentence per line
        yield from path.read_text(encoding="utf-8").splitlines()


def conversation_items(path, minimum):
    import jieba

    counts = Counter()
    for text in utterances(path):
        for chunk in re.findall("[一-龥]+", text):
            # Include individual characters from words too, e.g. names.
            counts.update(chunk)
            counts.update(w for w in jieba.cut(chunk, HMM=False) if 2 <= len(w) <= 4)
            if 5 <= len(chunk) <= 12:
                counts[chunk] += 1
    for text, count in counts.items():
        if count >= minimum or len(text) >= 5:
            yield text, lazy_pinyin(text)


def codes(text, py):
    if len(py) != len(text) or any(not re.fullmatch("[a-z]+", p) for p in py):
        return
    full = "".join(py)
    if len(py) == 1:
        yield "single", full
    elif len(py) <= 4:
        short = "".join(p[0] for p in py)
        initials = "".join(p[:2] if p.startswith(("zh", "sh", "ch")) else p[0] for p in py)
        partial = py[0] + short[1:]
        yield "word", full
        if short != full:
            yield "short", short
        if initials not in {short, full}:
            yield "initial", initials
        if partial not in {short, initials, full}:
            yield "mixed", partial
    elif len(py) <= 12:
        yield "sentence", full


def rows(items, limit):
    groups = defaultdict(set)
    for text, py in items:
        for group, code in codes(text, py):
            groups[group].add((code, text))
    for group in sorted(groups):
        for code, text in sorted(groups[group], key=lambda row: hashlib.sha256(
                (row[0] + "\t" + row[1]).encode()).digest())[:limit]:
            print(code, text, group, sep="\t")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path)
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--personal", action="store_true", help="local use only")
    source.add_argument("--conversation", action="store_true")
    parser.add_argument("--minimum", type=int, default=3)
    parser.add_argument("--limit", type=int, default=400)
    args = parser.parse_args()
    if args.conversation:
        items = conversation_items(args.path, args.minimum)
    else:
        items = (personal_items if args.personal else public_items)(args.path)
    rows(items, args.limit)
