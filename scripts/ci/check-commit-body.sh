#!/usr/bin/env bash
# Body checks for a message entering main. Three rules:
#   attribution  no AI-platform attribution: a line starting with Co-authored-by:, Assisted-by:, Generated-by:,
#                Made-with:, "Generated with" or "Made with" (list markers and emoji before it allowed) that names an
#                entry of ai-attribution-list.txt. Human co-authors pass.
#   trailer      a closing keyword line (Closes #N, or Refs #N on a release branch) sits in the last paragraph, and that
#                paragraph holds only trailers, with no blank line between it and the trailers above it. git reads only
#                the last paragraph as trailers, so a blank line in the middle hides the first half.
#   units        a change touching two or more release units (the packages paths in release-please-config.json)
#                declares "Coupled-Change: <why>" in the last paragraph. A repository without that file has no units
#                and skips this rule.
# The single source of the rules for the commit-msg and pre-push hooks, pr-message.yml and the daily history check.
#
# usage: check-commit-body.sh [--only attribution|trailer|units] --commit <sha>
#        check-commit-body.sh [--only attribution|trailer|units] --message <file|-> [--cached | --diff <rev-range>]
#   --commit <sha>   message and changed files both from the commit
#   --message        message from a file, or - for stdin; changed files from the index (--cached) or a diff
#                    (--diff origin/main...HEAD). Without either, the units rule is skipped.
# Exit 1 on a violation, each one reported on stderr.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../lib/common.sh"
usage() { die "usage: check-commit-body.sh [--only attribution|trailer|units] (--commit <sha> | --message <file|-> [--cached | --diff <rev-range>])"; }

only="" commit="" msg_src="" files_from="" diff_range=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --only) only="${2:-}"; [[ "$only" == attribution || "$only" == trailer || "$only" == units ]] || usage; shift 2 ;;
    --commit) commit="${2:?}"; files_from=commit; shift 2 ;;
    --message) msg_src="${2:?}"; shift 2 ;;
    --cached) files_from=cached; shift ;;
    --diff) files_from="diff"; diff_range="${2:?}"; shift 2 ;;
    *) usage ;;
  esac
done
[[ -n "$commit" || -n "$msg_src" ]] || usage

# Read the message before changing directory: a hook gets a path relative to where git started it.
if [[ -n "$commit" ]]; then message="$(git log -1 --format=%B "$commit")"
elif [[ "$msg_src" == - ]]; then message="$(cat)"
else message="$(cat "$msg_src")"; fi
cd "$REPO_ROOT"
# A PR body arrives with CRLF line ends. Under commit.cleanup scissors, git drops everything from its scissors line on.
message="${message//$'\r'/}"
message="$(sed -E '/^[#;] -+ >8 -+$/,$d' <<<"$message")"

bad=0

check_attribution() {
  local list="$here/ai-attribution-list.txt" kind value line l words n=0 hit
  local -a names=() emails=()
  while read -r kind value; do
    case "$kind" in name) names+=("${value,,}") ;; email) emails+=("${value,,}") ;; esac
  done < <(grep -vE '^[[:space:]]*(#|$)' "$list")
  while IFS= read -r line; do
    n=$((n + 1))
    # Only a line that starts with an attribution form counts, after any leading list marker, emoji or other
    # non-alphanumeric characters. Prose that merely contains "generated with" mid-sentence is not attribution.
    l="${line,,}"; l="${l#"${l%%[[:alnum:]]*}"}"
    [[ "$l" =~ ^(co-authored-by|assisted-by|generated-by|made-with):|^(generated|made)\ with\  ]] || continue
    words=" ${l//[^[:alnum:]]/ } " hit=""
    for value in "${names[@]}"; do [[ "$words" == *" $value "* ]] && { hit="$value"; break; }; done
    if [[ -z "$hit" ]]; then
      for value in "${emails[@]}"; do [[ "$l" == *"$value"* ]] && { hit="$value"; break; }; done
    fi
    [[ -n "$hit" ]] || continue
    printf '%s\n' >&2 "✗ 第 $n 行是 AI 平台署名（名單項目 ${hit}）：$line" \
      "  commit 與 PR 不加 AI 平台署名，刪掉這一行。人類 co-author 照留。"
    bad=1
  done <<<"$message"
}

# A trailer line is "Key: value" or a closing keyword "Closes #N" / "Refs #N".
trailer_re='^([A-Za-z][A-Za-z0-9-]*:[[:space:]]+[^[:space:]].*|(Closes|Refs)[[:space:]]+#[0-9]+)[[:space:]]*$'
closing_re='^(Closes|Refs)[[:space:]]+#[0-9]+[[:space:]]*$'
# Only these keys mark a paragraph as a misplaced trailer block; a looser match would flag prose such as "Note: ...".
known_trailer_re='^((Co-authored-by|Signed-off-by|Reviewed-by|Acked-by|Tested-by|Assisted-by|Coupled-Change|Release-As):[[:space:]]+[^[:space:]].*|(Closes|Refs)[[:space:]]+#[0-9]+)[[:space:]]*$'
check_trailer() {
  local -a paras=() cur=()
  local line last prev p
  # split into paragraphs by blank lines, skipping git's "#" help lines
  while IFS= read -r line; do
    [[ "$line" =~ ^# ]] && continue
    if [[ "$line" =~ ^[[:space:]]*$ ]]; then
      (( ${#cur[@]} )) && { paras+=("$(printf '%s\n' "${cur[@]}")"); cur=(); }
    else
      cur+=("$line")
    fi
  done <<<"$message"
  (( ${#cur[@]} )) && paras+=("$(printf '%s\n' "${cur[@]}")")
  (( ${#paras[@]} )) || return 0
  grep -qE "$closing_re" <<<"$message" || return 0
  last="${paras[$((${#paras[@]} - 1))]}"
  while IFS= read -r line; do
    [[ "$line" =~ $trailer_re ]] || {
      printf '%s\n' >&2 "✗ 關閉關鍵字（Closes #N 或 Refs #N）要在最後一段，而且最後一段只放 trailer，這一行不是 trailer：$line"
      bad=1; return 0
    }
  done <<<"$last"
  # the first paragraph is the subject ("feat: x" looks like a trailer but is not one)
  if (( ${#paras[@]} > 2 )); then
    prev="${paras[$((${#paras[@]} - 2))]}"
    p=1
    while IFS= read -r line; do [[ "$line" =~ $known_trailer_re ]] || { p=0; break; }; done <<<"$prev"
    if (( p )); then
      printf '%s\n' >&2 "✗ 最後一段的 trailer 前面有空行：git 只把最後一段讀成 trailer，上面那段 trailer 會被當成內文。把兩段併成一段，中間不空行。"
      bad=1
    fi
  fi
}

# The release unit of a file is the longest packages path it sits under; "." only takes files no other path claims.
check_units() {
  [[ -f "$CONFIG" && -n "$files_from" ]] || return 0
  local -a paths=() files=()
  local f p best
  mapfile -t paths < <(jq -r '.packages | keys[]' "$CONFIG")
  case "$files_from" in
    commit) mapfile -t files < <(git diff-tree --root --no-commit-id --name-only -r "$commit") ;;
    cached) mapfile -t files < <(git diff --cached --name-only) ;;
    diff) mapfile -t files < <(git diff --name-only "$diff_range") ;;
  esac
  declare -A units=()
  for f in "${files[@]}"; do
    [[ -n "$f" ]] || continue
    best=""
    for p in "${paths[@]}"; do
      p="${p%/}"
      if [[ "$p" == . || "$f" == "$p" || "$f" == "$p"/* ]] && (( ${#p} > ${#best} )); then best="$p"; fi
    done
    [[ -n "$best" ]] && units["$best"]=1
  done
  (( ${#units[@]} > 1 )) || return 0
  if awk 'NF && !/^#/ { last = NR } { line[NR] = $0 }
          END { s = last; while (s > 1 && line[s - 1] ~ /[^[:space:]]/) s--; for (i = s; i <= last; i++) print line[i] }' \
       <<<"$message" | grep -qiE '^Coupled-Change:[[:space:]]*[^[:space:]]'; then
    return 0
  fi
  printf '%s\n' >&2 "✗ 這個變更改到 ${#units[@]} 個單元，訊息最後一段沒有 Coupled-Change:" \
    "  本質上必須一起合時，在最後一段加 Coupled-Change: <為什麼必須一起合>；否則拆成每個單元各一個 commit。"
  bad=1
}

[[ -n "$only" && "$only" != attribution ]] || check_attribution
[[ -n "$only" && "$only" != trailer ]] || check_trailer
[[ -n "$only" && "$only" != units ]] || check_units
(( bad == 0 )) && printf '%s\n' "✓ 訊息內文符合規則${only:+（只查 ${only}）}"
exit "$bad"
