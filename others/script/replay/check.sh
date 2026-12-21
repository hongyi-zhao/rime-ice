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

# Select by text on a copy, then check the next use. Include commands which
# share their spelling with real words. No selected result goes into config.
printf '%s\n' $'nl\t奶酪\tshort' $'dt\t地铁\tshort' $'yanh\t焰火\tmixed' $'a\t阿\tsingle' |
    "$@" --repeat | awk -F '\t' '
        $2 > 1 && $3 == 1 && $4 == 1 { learned++ }
        $2 == 1 { already++ }
        END { if (NR != 4 || !learned || learned+already != 4) exit 1 }
    '
echo "rime_ice: 4 repeated selection checks passed"

# Optional fourth column replays a different spelling, even after accepting
# the first choice with full pinyin. Never displace the unrelated first result.
printf '%s\n' $'youyi\t友谊\tshort\tyy' $'xiagu\t峡谷\tshort\txg' $'xiuxian\t休闲\tshort\txx' |
    "$@" --repeat | awk -F '\t' '
        $3 == 1 && $4 > 0 && $4 <= 2 { reachable++ }
        END { if (NR != 3 || reachable != 3) exit 1 }
    '
echo "rime_ice: 3 alternate spelling checks passed"

# Build an absent phrase from three separate full-pinyin commits. Looking at
# the suggestion must not teach it. Selecting it should survive a fresh engine.
parts() {
    printf '%s\n' $'qing\t青\tselect' $'zhu\t竹\tselect' $'yuan\t院\tselect'
}
peek=$'qzy\t青竹院\tpeek'
# Never join across lines. A complete group from the previous line stays
# available until explicitly selected or invalidated by editing committed text.
for enter in '{Return}' '{KP_Enter}'; do
    {
        printf '%s\n' $'qing\t青\tselect' "$enter" $'zhu\t竹\tselect' $'yuan\t院\tselect' "$peek" '{BackSpace}'
        parts
        printf '%s\n' "$enter" "$peek" '{BackSpace}' "$peek"
    } | "$@" --learn | awk -F '\t' -v key="$enter" '
        $1=="select" && $3==1 {pieces++}
        (NR==4 || NR==9) && $2!=0 {bad=1}
        NR==8 && $2!=2 {bad=1}
        END {
            if (bad || pieces!=6 || NR!=9) {
                print "FAIL: separate commits and " key > "/dev/stderr"
                exit 1
            }
        }
    '
done
echo "rime_ice: Return, keypad Enter, line boundaries and BackSpace passed"
{
    parts
    printf '%s\n' "$peek" $'qzhy\t青竹院\tpeek' $'qingzy\t青竹院\tpeek'
} | "$@" --learn | awk -F '\t' '
    NR<=3 && $3==1 {pieces++}
    NR>3 && $2==2 {suggested++}
    END {if (NR!=6 || pieces!=3 || suggested!=3) exit 1}
    '
{
    printf '%s\n' "$peek"
    parts
    printf '%s\n' '{Return}' $'qzy\t青竹院\tselect'
} | "$@" --learn | awk -F '\t' '
    NR==1 && $2!=0 {bad=1}
    NR>1 && $3==1 {commits++}
    END {if (bad || NR!=5 || commits!=4) exit 1}
    '
printf '%s\n' "$peek" $'qingzhuyuan\t青竹院\tpeek' | "$@" --learn | awk -F '\t' '
    $2!=1 {bad=1}
    END {if (bad || NR!=2) exit 1}
    '
echo "rime_ice: separate commits, temporary suggestion and durable learning passed"
