#!/usr/bin/env bash
# Assert that every unit release-please released this run has its tag on origin. release-please.yml runs it right after the
# dispatch steps of the run that created the tags (releases_created == 'true'). A merged Release PR whose tag is missing, empty or
# not on origin would otherwise leave the run green and fail later, when merge-back-ready.sh or finalize-release.sh look for the
# final tag of the line. Run only in the run that created the tags: merge-back-ready.sh runs on every push and would report a
# false alarm there.
#
# For each path in PATHS the tag is the output "<path>--tag_name" of the release-please step. The path passes when that tag is
# not empty and `git ls-remote --tags origin refs/tags/<tag>` finds it. The paths that do not pass are listed, with the unit
# (component) of each, and the script exits 1. When origin cannot be read it exits 1 too, because the tags are then unchecked.
#
# usage: check-release-tags.sh
#   env: PATHS    JSON array of the paths release-please released (steps.rp.outputs.paths_released)
#        OUTPUTS  JSON object of the outputs of the release-please step (toJSON(steps.rp.outputs))
set -euo pipefail
source "$(dirname "$0")/../lib/common.sh"
cd "$REPO_ROOT"
paths="${PATHS:?PATHS is required (JSON array of released paths)}"
outputs="${OUTPUTS:?OUTPUTS is required (JSON of the release-please outputs)}"
[[ "$(jq -r 'type' <<<"$paths")" == array ]] || die "PATHS 不是 JSON 陣列：$paths"
missing=()
while IFS= read -r p; do
  [[ -n "$p" ]] || continue
  tag="$(jq -r --arg k "${p}--tag_name" '.[$k] // empty' <<<"$outputs")"
  unit="$(unit_component "$p" 2>/dev/null || true)"
  label="${unit}（${p}）"
  if [[ -z "$tag" ]]; then
    missing+=("${label}：release-please 沒有輸出 ${p}--tag_name")
    continue
  fi
  found="$(git ls-remote --tags origin "refs/tags/${tag}")" || die "讀不到 origin 的 tag，無法確認 ${tag}"
  [[ -n "$found" ]] || missing+=("${label}：origin 沒有 tag ${tag}")
done < <(jq -r '.[]' <<<"$paths")
if (( ${#missing[@]} )); then
  printf '✗ %s\n' "這次合併 Release PR 後，下列單元缺 tag：" "${missing[@]}" >&2
  exit 1
fi
info "✓ $(jq -r 'length' <<<"$paths") 個單元的 tag 都在 origin"
