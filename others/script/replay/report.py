"""Compare identical replays without printing input strings or user data."""
import argparse
from collections import defaultdict
from pathlib import Path
from statistics import median, quantiles


def read(path):
    for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        keys, target, group, times, *candidates = line.split("\t")
        times = list(map(int, times.split(",")))
        if len(times) != len(keys):
            raise ValueError(f"{path}: incomplete replay at row {n}")
        pos = next((i for i, word in enumerate(candidates[:10], 1) if word == target), 11)
        yield (keys, target, group), times, pos, candidates[:1]


def report(before, after):
    groups = defaultdict(list)
    for i, (a, b) in enumerate(zip(read(before), read(after), strict=True), 1):
        if a[0] != b[0]:
            raise ValueError(f"mismatched input at row {i}")
        groups[a[0][2]].append((a, b))
    if not groups:
        raise ValueError("no inputs")
    print("group N top1 top3 top5 top10 entered left first_changed key_p50_ms key_p95_ms")
    for group, rows in sorted(groups.items()):
        hits = []
        for limit in (1, 3, 5, 10):
            hits.append("/".join(str(sum(r[j][2] <= limit for r in rows)) for j in (0, 1)))
        entered = sum(a[2] > 10 >= b[2] for a, b in rows)
        left = sum(a[2] <= 10 < b[2] for a, b in rows)
        changed = sum(a[3] != b[3] for a, b in rows)
        times = [[t / 1000 for row in rows for t in row[j][1]] for j in (0, 1)]
        print(group, len(rows), *hits, entered, left, changed,
              "/".join(f"{median(ts):.2f}" for ts in times),
              "/".join(f"{quantiles(ts, n=100, method='inclusive')[94] if len(ts)>1 else ts[0]:.2f}"
                       for ts in times))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    args = parser.parse_args()
    report(args.before, args.after)
