"""Combine wordfreq and SUBTLEX-CH in a local, deterministic ranking table."""
import argparse
import hashlib
from math import log10
from pathlib import Path
import re
from zipfile import ZipFile

from wordfreq import get_frequency_dict

HERE = Path(__file__).resolve().parent
HAN = re.compile("[一-龥]{1,6}")


def contextual_diversity(directory):
    # Cai & Brysbaert (2010), doi:10.1371/journal.pone.0010729.
    # CD counts distinct subtitle contexts. For single characters count
    # appearances inside words too, using the CHR table instead of WF.
    result = {}
    for line in (HERE / "corpora.sha256").read_text(encoding="ascii").splitlines():
        digest, filename = line.split()
        path = directory / filename
        if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
            raise ValueError(f"SUBTLEX-CH checksum mismatch: {filename}")
        unit = {"subtlexchchr.zip": "CHR", "subtlexchwf.zip": "WF"}[filename]
        with ZipFile(path) as archive:
            text = archive.read(f"SUBTLEX-CH-{unit}").decode("gb18030").splitlines()
        count = int(re.search(r"count: ([\d,]+)", text[0])[1].replace(",", ""))
        assert text[2].split("\t")[4].endswith("-CD")
        for row in text[3:]:
            fields = row.split("\t")
            word = fields[0]
            if (len(word) == 1) == (unit == "CHR") and HAN.fullmatch(word):
                result[word] = log10(int(fields[4]) / count) + 9
    return result


def blend(usage, diversity, threshold, ratio):
    # Apply the floor to each corpus separately. Missing vocabulary in
    # either source must not cancel evidence provided by the other one.
    return ((1 - ratio) * max(usage - threshold, 0)
            + ratio * max(diversity - threshold, 0))


def main(directory):
    usage = get_frequency_dict("zh", wordlist="large")
    diversity = contextual_diversity(directory)
    print("# ice-v2\tsingle-or-initials\tzh-ch-sh\tmixed")
    for word in sorted(usage.keys() | diversity.keys()):
        if not HAN.fullmatch(word):
            continue
        u = log10(usage[word]) + 9 if word in usage else 0
        d = diversity.get(word, 0)
        scores = ([blend(u, d, 3.6, 0.35), 0, 0] if len(word) == 1 else [
            blend(u, d, 3.7, 0.20),
            blend(u, d, 3.8, 0.40),
            blend(u, d, 3.1, 0.15),
        ])
        if max(scores) >= 0.001:
            print(word, *(f"{score:.3f}" for score in scores), sep="\t")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("corpora", type=Path, help="verified SUBTLEX-CH ZIPs")
    main(parser.parse_args().corpora)
