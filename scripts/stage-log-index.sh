#!/usr/bin/env bash
# Build an index.html for /log/ that lists every run directory, including runs
# from previous publishes.
#
# publish-repo.sh generates its indexes from the staged tree, which only holds the
# current run. Now that each run is archived under its own directory, that index
# would hide every older run even though their files are still in the bucket, so
# the /log/ listing is rebuilt from the directory names that actually exist.
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: stage-log-index.sh <output-dir> [run-dir...]" >&2
  echo "  run-dir  directory names under log/, e.g. 2026-12-01-46640252167" >&2
  exit 1
fi

output_dir="$1"
shift

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

rm -rf "$output_dir"
mkdir -p "$output_dir"

if (( $# == 0 )); then
  echo "Warning: no run directories supplied; writing an empty /log/ index" >&2
  "$script_dir/generate-index.sh" "$output_dir" \
    "ZGS · Build logs · Generated $(date -u '+%Y-%m-%d %H:%M UTC')"
  exit 0
fi

for run_dir in "$@"; do
  if [[ ! "$run_dir" =~ ^[A-Za-z0-9._-]+$ || "$run_dir" == "." || "$run_dir" == ".." ]]; then
    echo "Warning: skipping unusable run directory name: $run_dir" >&2
    continue
  fi
  mkdir -p "$output_dir/$run_dir"
  # Name starts with the run date; use it for the listing timestamp so an old run
  # does not appear to have been published just now.
  if [[ "$run_dir" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})- ]]; then
    touch -d "${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]} 00:00:00 UTC" \
      "$output_dir/$run_dir" 2>/dev/null || true
  fi
done

"$script_dir/generate-index.sh" "$output_dir" \
  "ZGS · Build logs · Generated $(date -u '+%Y-%m-%d %H:%M UTC')"

echo "Generated a /log/ index covering $(($#)) run director(y|ies)" >&2
