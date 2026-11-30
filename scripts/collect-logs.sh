#!/usr/bin/env bash
# Copy collected build logs into the staged repository tree so that they are
# published under /log/ alongside the packages and get a browsable index.
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: collect-logs.sh <logs-dir> <publish-root>" >&2
  exit 1
fi

logs_dir="$1"
publish_root="$2"

if [[ ! -d "$publish_root" ]]; then
  echo "Error: publish root not found: $publish_root" >&2
  exit 1
fi

# Building can fail for individual packages; that is a warning here, not an
# error, so a partially populated log directory still gets published.
if [[ ! -d "$logs_dir" ]]; then
  echo "Warning: no build logs found at $logs_dir; publishing an empty /log/" >&2
  mkdir -p "$publish_root/log"
  exit 0
fi

target_dir="$publish_root/log"
mkdir -p "$target_dir"

shopt -s nullglob
logs=("$logs_dir"/*.log "$logs_dir"/*/*.log)
shopt -u nullglob

if (( ${#logs[@]} == 0 )); then
  echo "Warning: no .log files under $logs_dir; publishing an empty /log/" >&2
  exit 0
fi

for log in "${logs[@]}"; do
  name="$(basename -- "$log")"
  # Names are derived from the upstream URL by the workflow; keep them flat and
  # safe so a malformed name cannot escape /log/.
  name="${name//[^A-Za-z0-9._-]/_}"
  case "$name" in
    .|..|'') echo "Warning: skipping unusable log name for $log" >&2; continue ;;
  esac
  cp -f "$log" "$target_dir/$name"
done

echo "Collected ${#logs[@]} build log(s) into $target_dir" >&2
