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

# Ten characters in eight commits. A private session must leave no joined
# candidate. In normal mode no whole-word selection precedes the restart.
long_parts() {
    printf '%s\n' $'qing\t青\tselect' $'zhu\t竹\tselect' $'yun\t云\tselect' $'feng\t峰\tselect' \
        $'xing\t星\tselect' $'hai\t海\tselect' $'yanjiu\t研究\tselect' $'zhongxin\t中心\tselect'
}
long_peek=$'qzyfxhyjzx\t青竹云峰星海研究中心\tpeek'
{
    echo '{Private}'
    long_parts
    printf '%s\n' '{Return}' '{Normal}' "$long_peek"
} | "$@" --learn | awk -F '\t' '
    NR<=8 && $3==1 {n++}
    END {if (NR!=9 || n!=8 || $2!=0) exit 1}'
{
    long_parts
    printf '%s\n' '{Return}' "$long_peek" $'qzhyfxhyjzhx\t青竹云峰星海研究中心\tpeek' \
        $'qingzyfxhyjzx\t青竹云峰星海研究中心\tpeek'
} | "$@" --learn | awk -F '\t' '
    NR<=8 && $3==1 {n++}
    NR>8 && $2>0 && $2<=2 {found++}
    END {if (NR!=11 || n!=8 || found!=3) exit 1}'
printf '%s\n' "$long_peek" $'qingzhuyunfengxinghaiyanjiuzhongxin\t青竹云峰星海研究中心\tpeek' |
    "$@" --learn | awk -F '\t' '$2<1 || $2>2 {bad=1} END {if (bad || NR!=2) exit 1}'
echo "rime_ice: privacy, ten-character learning, mixed spelling and restart passed"

# Recover the two initials s and h even if the speller prefers the digraph.
printf '%s\n' $'shan\t山\tselect' $'hai\t海\tselect' $'tu\t图\tselect' $'shu\t书\tselect' \
    $'guan\t馆\tselect' '{Period}' | "$@" --learn |
    awk -F '\t' '$3!=1 {bad=1} END {if (bad || NR!=5) exit 1}'
printf 'shtsg\t山海图书馆\tselect\n' | "$@" --learn |
    awk -F '\t' 'END {if (NR!=1 || $2>2 || $3!=1) exit 1}'
echo "rime_ice: punctuation, ambiguous initials and selection after restart passed"

# Exercise the replay reader and the learner beyond 8 commits and 128 keys.
name='' initials='' full=''
for ((i=0; i<17; ++i)); do
    name+=青竹
    initials+=qz
    full+=qingzhu
done
{
    for ((i=0; i<17; ++i)); do printf 'qing\t青\tselect\nzhu\t竹\tselect\n'; done
    printf 'yan\t研\tselect\njiu\t究\tselect\nzhong\t中\tselect\nxin\t心\tselect\n{Return}\n'
} | "$@" --learn | awk -F '\t' '$3!=1 {bad=1} END {if (bad || NR!=38) exit 1}'
printf '%s\t%s\tpeek\n' "$initials"yjzx "$name"研究中心 "$full"yanjiuzhongxin "$name"研究中心 |
    "$@" --learn | awk -F '\t' '$2<1 || $2>2 {bad=1} END {if (bad || NR!=2) exit 1}'
echo "rime_ice: 38 separate commits and 133 full-pinyin keys passed"

# Independent commits with a sentence on either side of one unseen name.
# Do not train by selecting the target. Reopen the engine before testing recall.
printf '%s\n' $'wo\t我\tselect' $'mingtian\t明天\tselect' $'qu\t去\tselect' \
    $'beijing\t北京\tselect' $'tian\t天\tselect' $'jian\t健\tselect' $'binguan\t宾馆\tselect' \
    $'kaihui\t开会\tselect' '{Return}' $'gao\t高\tselect' $'zhi\t志\tselect' $'yuan\t远\tselect' \
    '{Return}' $'kaer\t卡尔\tselect' '{Return}' | "$@" --learn |
    awk -F '\t' '$3!=1 {bad=1} END {if (bad || NR!=12) exit 1}'
# The two letters in ke can be the initials k and e. Inserting the learned
# name must leave the normal Chinese candidates available alongside it.
printf '%s\n' $'bjtjbg\t北京天健宾馆\tpeek' $'gzy\t高志远\tpeek' $'ke\t卡尔\tpeek' \
    $'ke\t克\tpeek' | "$@" --learn | awk -F '\t' '
    $1!="peek" || $2<1 || $2>(NR==4 ? 10 : 2) {bad=1}
    END {if (bad || NR!=4) exit 1}'
echo "rime_ice: embedded name, personal name and ambiguous vowel initials passed"

# An ambiguous surname and a branch-office suffix can both resemble other
# parts of speech. Commit each character exactly once, then query in a new engine.
printf '%s\n' $'zhang\t张\tselect' $'lu\t路\tselect' '{Return}' \
    $'jiao\t交\tselect' $'tong\t通\tselect' $'yin\t银\tselect' $'hang\t行\tselect' \
    $'si\t四\tselect' $'chuan\t川\tselect' $'sheng\t省\tselect' $'fen\t分\tselect' \
    $'hang\t行\tselect' '{Return}' | "$@" --learn |
    awk -F '\t' '$3!=1 {bad=1} END {if (bad || NR!=11) exit 1}'
printf '%s\n' $'zl\t张路\tpeek' $'jtyhscsfh\t交通银行四川省分行\tpeek' |
    "$@" --learn | awk -F '\t' '$2<1 || $2>2 {bad=1} END {if (bad || NR!=2) exit 1}'
echo "rime_ice: ambiguous surname and organization suffix after restart passed"
