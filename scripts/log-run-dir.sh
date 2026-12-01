#!/usr/bin/env bash
# Print the archive directory used for one workflow run's build logs, e.g.
#   run started 2026-12-01T11:50:08Z, run id 46640252167 -> 2026-12-01-46640252167
#
# Logs are published under /log/<run-dir>/<owner>-<repo>.log so that every run
# keeps its own directory and older runs are never overwritten. The name is
# derived here rather than in the workflow for the same reason as
# log-file-name.sh: shell mistakes inside a `run:` block only surface in CI.
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: log-run-dir.sh <run-started-at> <run-id>" >&2
  echo "  run-started-at  ISO-8601 timestamp, e.g. 2026-12-01T11:50:08Z" >&2
  echo "  run-id          numeric workflow run id" >&2
  exit 1
fi

started_at="$1"
run_id="$2"

# Accept an ISO-8601 timestamp and take its UTC date. Everything after the date
# part is deliberately ignored: the run id already makes the directory unique.
if [[ ! "$started_at" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})T[0-9]{2}:[0-9]{2}:[0-9]{2} ]]; then
  echo "Error: invalid run start time: $started_at" >&2
  echo "Expected an ISO-8601 timestamp such as 2026-12-01T11:50:08Z" >&2
  exit 1
fi
year="${BASH_REMATCH[1]}"
month="${BASH_REMATCH[2]}"
day="${BASH_REMATCH[3]}"

# The run id becomes a path component, so it must be digits only.
if [[ ! "$run_id" =~ ^[0-9]+$ ]]; then
  echo "Error: invalid workflow run id: $run_id" >&2
  exit 1
fi

printf '%s-%s-%s-%s\n' "$year" "$month" "$day" "$run_id"
