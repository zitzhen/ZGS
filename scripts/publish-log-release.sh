#!/usr/bin/env bash
# Create the GitHub release for one archived build-log run with that run's log
# files attached.
#
# The release is created as a DRAFT, the assets are uploaded, and only then is it
# published. The log repository has immutable releases enabled, and GitHub rejects
# asset uploads to a release that has already been published (HTTP 422, "Cannot
# upload assets to an immutable release"), so uploading before publishing is the
# only order that works.
#
# Because a published release cannot be modified, re-running is handled by
# deleting a draft left over from a previous attempt or by providing a separate
# repository-level guarantee: an already published release is detected and left
# alone rather than patched.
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

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

api="https://api.github.com/repos/$repo"
tag="$run_dir"
title="Build logs $run_dir"
run_id="${run_dir##*-}"
body="Build logs of the ZGS publish run archived in \`$run_dir/\`.

- Build run: https://github.com/zitzhen/ZGS/actions/runs/$run_id
- Browsable copy: https://apt-general.zitzhen.cn/log/$run_dir/"

# The boolean fields must be real JSON booleans; "False" as a string is rejected.
# Created as a draft so the assets can be attached before publication; see the
# note at the top of this script.
create_payload="$(TAG="$tag" TITLE="$title" BODY="$body" python3 -c '
import json, os
print(json.dumps({
    "tag_name": os.environ["TAG"],
    "name": os.environ["TITLE"],
    "body": os.environ["BODY"],
    "draft": True,
    "prerelease": False,
    "generate_release_notes": False,
}))
')"

auth=(-H "Authorization: Bearer $token" -H 'Accept: application/vnd.github+json')

# Look for an existing release for this run. A published immutable release can no
# longer be changed, so it is treated as already done; only a draft is reused.
existing="$(curl -fsS "${auth[@]}" "$api/releases/tags/$tag" 2>/dev/null || true)"

release_id=""
if [[ -n "$existing" ]]; then
  read -r existing_id existing_draft <<<"$(printf '%s' "$existing" | python3 -c '
import json, sys
release = json.load(sys.stdin)
print(release.get("id", ""), "true" if release.get("draft") else "false")
')"

  if [[ -n "$existing_id" && "$existing_draft" == "true" ]]; then
    echo "Reusing the draft release $tag (id $existing_id)" >&2
    release_id="$existing_id"
  elif [[ -n "$existing_id" ]]; then
    echo "Release $tag is already published; leaving it untouched" >&2
    exit 0
  fi
fi

if [[ -z "$release_id" ]]; then
  echo "Creating draft release $tag" >&2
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
  echo "Warning: no .log files in $run_path; publishing an empty release" >&2
fi

# Upload while still a draft: the repository has immutable releases enabled, so
# assets cannot be added once the release is published. Existing assets are
# replaced, which keeps a retried run from duplicating them.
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
for asset in "${assets[@]:-}"; do
  [[ -z "$asset" ]] && continue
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

# Every asset is in place, so publish. This is the step that would be impossible
# to follow up on afterwards, since the release becomes immutable.
echo "Publishing release $tag" >&2
publish_body="$tmp_dir/publish.json"
publish_status="$(curl -sS -o "$publish_body" -w '%{http_code}' -X PATCH "${auth[@]}" \
  -H 'Content-Type: application/json' \
  --data '{"draft": false, "prerelease": false}' "$api/releases/$release_id")"

if [[ "$publish_status" != "2"* ]]; then
  # GitHub records the tag of an immutable release permanently: deleting that
  # release does not free the tag, and reusing it fails with
  # "tag_name was used by an immutable release". Report that instead of a bare
  # curl exit code, because the assets are already uploaded and the release is
  # otherwise complete.
  if grep -q 'immutable release' "$publish_body" 2>/dev/null; then
    echo "Error: the tag $tag was used by a previously deleted immutable release" >&2
    echo "       and GitHub will not reuse it. The draft release $release_id has" >&2
    echo "       all $uploaded asset(s) attached; pick a new tag for this run." >&2
    exit 1
  fi
  echo "Error: publishing the release failed with HTTP $publish_status" >&2
  cat "$publish_body" >&2 || true
  exit 1
fi

echo "Release $tag published with $uploaded asset(s)" >&2
