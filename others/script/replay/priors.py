"""Generate a compact local Zipf table. Requires wordfreq==3.1.1, no input log."""
from math import log10
import re

from wordfreq import get_frequency_dict


def main():
    for word, probability in sorted(get_frequency_dict("zh", wordlist="large").items()):
        if re.fullmatch(r"[一-龥]{1,6}", word):
            score = log10(probability) + 9
            if score >= 3.8:
                print(word, round(score, 2), sep="\t")


if __name__ == "__main__":
    main()
