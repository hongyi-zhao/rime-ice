#!/usr/bin/env bash
# Exercise upstream full-pinyin commits in a disposable user directory.
# Arguments are the replay command (including the two directory arguments).
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
cases=../smoke/cases/rime_ice/input_cases.tsv
keys=() expected=()
while IFS=$'\t' read -r name schema keyspec result; do
    [[ $name != '#'* && $schema == rime_ice ]] || continue
    keys+=("$keyspec")
    expected+=("$result")
done < "$cases"
(( ${#keys[@]} > 0 ))
output=$(printf '%s\n' "${keys[@]}" | "$@" --commit)
mapfile -t actual <<< "$output"
[[ ${#actual[@]} == "${#keys[@]}" ]]
for i in "${!keys[@]}"; do
    want=${expected[i]}
    case $want in
        @today:*) want=$(date "+${want#@today:}") ;;
        @regex:*) pattern=${want#@regex:}
            if [[ ${actual[i]} =~ $pattern ]]; then continue; fi ;;
    esac
    if [[ ${actual[i]} != "commit: $want" ]]; then
        printf 'FAIL %s: %s, expected %s\n' "${keys[i]}" "${actual[i]}" "$want" >&2
        exit 1
    fi
done
printf 'rime_ice: %d upstream commit checks passed\n' "${#keys[@]}"

# A buffering filter placed after uniquifier used to repeat emoji in these menus.
printf 'yanh\t焰火\tmixed\nkaip\t开辟\tmixed\nnaoh\t脑海\tmixed\n' |
    REPLAY_DEPTH=60 "$@" | awk -F '\t' '
    {
        delete seen
        found = 0
        for (i=5; i<=NF; ++i) {
            if (seen[$i]++) bad=1
            if ($i == $2) found=1
        }
        if (!found) bad=1
    }
    END { if (bad || NR != 3) exit 1 }
    '
echo "rime_ice: 3 candidate deduplication checks passed"
