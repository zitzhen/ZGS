#!/usr/bin/env bash
# Create (or update) the GitHub release for one archived build-log run and attach
# that run's log files as release assets.
#
# Releases are idempotent: re-running a publish for the same run updates the
# existing release and replaces its assets instead of failing, so a retried
# workflow does not error out.
set -euo pipefail

if [[ $# -ne 4 ]]; then
  echo "Usage: publish-log-release.sh <log-repo> <run-dir> <checkout> <token>" >&2
  echo "  log-repo  owner/name of the log repository" >&2
  echo "  run-dir   the archived run directory, e.g. 2026-12-01-46640252167" >&2
  echo "  checkout  path to the checked-out log repository holding run-dir" >&2
  echo "  token     GitHub App installation token" >&2
  exit 1
fi

repo="$1"
run_dir="$2"
checkout="$3"
token="$4"

if [[ ! "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
  echo "Error: invalid repository slug: $repo" >&2
  exit 1
fi
if [[ ! "$run_dir" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]+$ ]]; then
  echo "Error: invalid run directory: $run_dir" >&2
  exit 1
fi
if [[ -z "$token" ]]; then
  echo "Error: empty token" >&2
  exit 1
fi

# The checkout is passed in explicitly. Deriving it from this script's own
# location used to resolve to the ZGS source repository in CI, not to the log
# repository clone, so the run directory was never found and no release was made.
if [[ ! -d "$checkout" ]]; then
  echo "Error: log repository checkout not found: $checkout" >&2
  exit 1
fi

run_path="$checkout/$run_dir"

if [[ ! -d "$run_path" ]]; then
  echo "Error: run directory not found: $run_path" >&2
  exit 1
fi

api="https://api.github.com/repos/$repo"
tag="$run_dir"
title="Build logs $run_dir"
run_id="${run_dir##*-}"
body="Build logs of the ZGS publish run archived in \`$run_dir/\`.

- Build run: https://github.com/zitzhen/ZGS/actions/runs/$run_id
- Browsable copy: https://apt-general.zitzhen.cn/log/$run_dir/"

# The boolean fields must be real JSON booleans; "False" as a string is rejected.
create_payload="$(TAG="$tag" TITLE="$title" BODY="$body" python3 -c '
import json, os
print(json.dumps({
    "tag_name": os.environ["TAG"],
    "name": os.environ["TITLE"],
    "body": os.environ["BODY"],
    "draft": False,
    "prerelease": False,
    "generate_release_notes": False,
}))
')"

update_payload="$(TITLE="$title" BODY="$body" python3 -c '
import json, os
print(json.dumps({
    "name": os.environ["TITLE"],
    "body": os.environ["BODY"],
    "draft": False,
    "prerelease": False,
}))
')"

auth=(-H "Authorization: Bearer $token" -H 'Accept: application/vnd.github+json')

existing_id="$(curl -fsS "${auth[@]}" "$api/releases/tags/$tag" 2>/dev/null \
  | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))' 2>/dev/null || true)"

if [[ -n "$existing_id" ]]; then
  echo "Updating the existing release $tag (id $existing_id)" >&2
  release_id="$existing_id"
  curl -fsS -X PATCH "${auth[@]}" -H 'Content-Type: application/json' \
    --data "$update_payload" "$api/releases/$release_id" >/dev/null
else
  echo "Creating release $tag" >&2
  release_id="$(curl -fsS -X POST "${auth[@]}" \
    -H 'Content-Type: application/json' --data "$create_payload" "$api/releases" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))')"
fi

if [[ -z "$release_id" ]]; then
  echo "Error: could not create or find the release for $tag" >&2
  exit 1
fi

shopt -s nullglob
assets=("$run_path"/*.log)
shopt -u nullglob

if (( ${#assets[@]} == 0 )); then
  echo "Warning: no .log files in $run_path; the release has no assets" >&2
  exit 0
fi

# Snapshot the existing assets once, so a retry replaces instead of duplicating.
declare -A asset_ids=()
while IFS=$'\t' read -r asset_name asset_id; do
  [[ -n "$asset_name" ]] && asset_ids["$asset_name"]="$asset_id"
done < <(
  curl -fsS "${auth[@]}" "$api/releases/$release_id/assets?per_page=100" \
    | python3 -c '
import json, sys
for asset in json.load(sys.stdin):
    print("%s\t%s" % (asset["name"], asset["id"]))
'
)

uploaded=0
for asset in "${assets[@]}"; do
  asset_name="$(basename -- "$asset")"

  if [[ -n "${asset_ids[$asset_name]:-}" ]]; then
    echo "Replacing the existing asset $asset_name" >&2
    curl -fsS -X DELETE "${auth[@]}" \
      "https://api.github.com/repos/$repo/releases/assets/${asset_ids[$asset_name]}" >/dev/null
  fi

  curl -fsS -X POST -H "Authorization: Bearer $token" \
    -H 'Accept: application/vnd.github+json' \
    -H 'Content-Type: text/plain' \
    --data-binary "@$asset" \
    "https://uploads.github.com/repos/$repo/releases/$release_id/assets?name=$asset_name" >/dev/null
  uploaded=$((uploaded + 1))
  echo "Uploaded $asset_name" >&2
done

echo "Release $tag is live with $uploaded asset(s)" >&2
