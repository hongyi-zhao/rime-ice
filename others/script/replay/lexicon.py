"""Compile a local, suffix-indexed segmentation lexicon. Never read user data."""
from collections import Counter
from importlib.resources import files
import math
from pathlib import Path
import re
import struct
import sys

ROOT = Path(__file__).resolve().parents[3]
HAN = re.compile(r"[\u3400-\u9fff\uf900-\ufaff\U00020000-\U000323af]+")
BUCKETS = 65536
NUMBER = re.compile(r"第?[零〇一二两三四五六七八九十百千万亿]+")
QUESTION = re.compile("多少|什么|怎样|怎么|哪[个里儿些]|为啥|是否|有没有|能不能")


def noun_evidence(words):
    """Estimate log likelihood ratios and distinct noun endings from Jieba.

    Count noun types rather than their absolute frequency so rare names count.
    Give common non-noun uses more weight, especially for function words.
    """
    nouns, other, endings = Counter(), Counter(), Counter()
    leading, following, background = Counter(), Counter(), Counter()
    for word, (frequency, tag) in words.items():
        if tag in ("nr", "nrfg") and len(word) > 1:
            leading[word[0]] += 1
            following.update(word[1:])
        else:
            background.update(word)
        if tag.startswith("n") and len(word) > 1:
            endings[word[-1]] += 1
            for char in word:
                nouns[char] += 1 + int(tag != "n")
        else:
            weight = 1 + math.log1p(frequency)
            for char in word:
                other[char] += weight
    ratio = other.total() / nouns.total()
    # Contrast name-initial and following characters against all other words.
    # Smoothing keeps a single rare character from deciding the whole span.
    def role(counts):
        scale = background.total() / counts.total()
        return {ch: round(100 * math.log((n + 0.5) * scale / (background[ch] + 10)))
                for ch, n in counts.items()}

    initial, continuation = role(leading), role(following)
    # Dense BMP lookup. Unobserved characters (also outside the BMP) are neutral.
    table = bytearray(8 * BUCKETS)
    for char in nouns.keys() | other.keys():
        if ord(char) < BUCKETS:
            odds = (1 + nouns[char]) * ratio / (ratio + other[char])
            struct.pack_into("<hHhh", table, 8 * ord(char), round(100 * math.log(odds)),
                             endings[char], initial.get(char, -300), continuation.get(char, -300))
    return table


def main(out):
    # jieba 0.42.1 supplies word frequencies and part-of-speech tags. Only
    # source lexicons contribute evidence for productive nominal suffixes.
    words = {}
    with files("jieba").joinpath("dict.txt").open(encoding="utf8") as dictionary:
        for row in dictionary:
            word, frequency, tag = row.split()
            if HAN.fullmatch(word):
                words[word] = (int(frequency), tag)
    signals = noun_evidence(words)
    total = sum(n for n, _ in words.values())
    heads = {word for word, (_, tag) in words.items()
             if tag in {"n", "nt", "nz", "vn"} and len(word) > 1}
    productivity = Counter()
    expansions = Counter()
    joins = {}
    endings = Counter()
    modifiers = Counter()
    domain = set()
    native = set()

    def nominal(word):
        tag = words.get(word, (0, ""))[1]
        return tag.startswith("n") or tag in {"j", "l", "vn"}

    for name in ("base", "ext", "tencent", "others"):
        with (ROOT / "cn_dicts" / f"{name}.dict.yaml").open(encoding="utf8") as table:
            for row in table:
                if "\t" not in row:
                    continue
                word = row.partition("\t")[0]
                if not HAN.fullmatch(word):
                    continue
                # Dialogue fragments are valid completions in the source
                # dictionary but unreliable as evidence of a name or compound.
                if word in native or QUESTION.search(word):
                    continue
                native.add(word)
                for start in range(1, len(word) - 1):
                    tail = word[start:]
                    left = word[:start]
                    # Corroborate nested terms with actual longer forms from
                    # the dictionaries, independent of how the user types them.
                    if start > 1 and nominal(left) and nominal(tail):
                        if word not in words:
                            domain.add(word)
                    if tail in heads:
                        productivity[tail] += 1
                        if start > 1:
                            expansions[left] += 1
                        # A verb can be a modifier inside a recurring compound.
                        # Count distinct surrounding forms, not the raw frequency
                        # of the verb in isolation.
                        for pos in range(start - 1):
                            if words.get(word[pos:start], (0, ""))[1] == "v":
                                modifiers[word[pos:]] += 1
                    if words.get(tail, (0, ""))[1] == "v" and start > 1:
                        if word not in words and nominal(left) and name == "base":
                            domain.add(word)
                        # A nominal root followed by two actions is ambiguous.
                        # Use it only when both the shorter nested term and
                        # independent longer derivatives exist in the corpus.
                        if word not in words:
                            joins[word] = left
                        for pos in range(1, start - 1):
                            endings[word[pos:]] += 1

    # Trust an additional Rime compound if its parts are also headwords.
    # Whole sentences occur in these dictionaries too. Require a nominal
    # head or an attested nominal modifier followed by an action noun.
    compounds = set()
    for word in native:
        if word in words or word in domain:
            continue
        if words.get(word[0], (0, ""))[1].startswith(("r", "u", "y")):
            continue
        for cut in range(2, len(word) - 1):
            left, right = word[:cut], word[cut:]
            if right not in native:
                continue
            freq, tag = words.get(left, (0, ""))
            if left not in native:
                # A technical modifier can itself consist of two headwords.
                if not nominal(right) or not any(
                        nominal(left[:i]) and left[i:] in native for i in range(2, cut - 1)):
                    continue
            if not (nominal(left) or tag in {"a", "b", "z", ""} or (tag == "v" and freq <= 500)):
                continue
            tail_tag = words.get(right, (0, ""))[1]
            if nominal(right) or tail_tag == "v" or (not tail_tag and nominal(right[-1])):
                compounds.add(word)
                break

    for word, left in joins.items():
        if (left in domain or word in compounds) and endings[word] >= 2:
            words[word] = (endings[word], "nc")
    for word in domain:
        words.setdefault(word, (1, "nz"))
    for word, count in modifiers.items():
        if count >= 3:
            words.setdefault(word, (count, "nz"))

    for word in compounds:
        words.setdefault(word, (1, "nd"))

    # Index by the last two code points. The Lua reader compares the complete
    # text, so collisions do not change a segmentation or impose a length cap.
    buckets = [bytearray() for _ in range(BUCKETS)]
    for word, (freq, tag) in sorted(words.items()):
        if len(word) > 1 and freq <= 10:
            if words.get(word[-1], (0, ""))[1] == "y":
                continue  # Leave a final modal particle as its own boundary.
            if words.get(word[0], (0, ""))[1] == "zg" and words.get(word[1:], (0, ""))[1] == "a":
                continue  # An intensifier followed by an adjective.
        if len(word) > 1 and tag in {"m", "v"} and freq <= 500 and expansions[word] >= 4:
            if tag != "m" or words.get(word[-1], (0, ""))[1] != "q":
                tag += "b"  # Candidate attributive usage before a noun.
        if tag == "m" and NUMBER.fullmatch(word):
            tag = "mb"
        key = (ord(word[-1]) + (137 * ord(word[-2]) if len(word) > 1 else 0)) % BUCKETS
        score = round(100 * math.log(total / max(1, freq)))
        heads_seen = max((productivity[word[i:]] for i in range(len(word) - 1)), default=0)
        buckets[key].extend(f"{word}\t{tag}\t{score}\t{heads_seen}\n".encode())
    out.write(b"ICESEG2\n")
    out.write(signals)
    offset = 8 + len(signals) + (BUCKETS + 1) * 4
    for bucket in buckets:
        out.write(struct.pack("<I", offset))
        offset += len(bucket)
    out.write(struct.pack("<I", offset))
    out.writelines(buckets)


if __name__ == "__main__":
    main(sys.stdout.buffer)
