#!/usr/bin/env bash
# Regression test for build-deb.sh exit statuses.
#
# An EXIT trap's status replaces the status the script was reporting. When the
# cleanup trap ended on a failing `[[ -n "$work_dir" ]]` test, a successful build
# exited 1: every build was reported as failed, `publish` was skipped, and the
# repository was never updated. This test pins both directions.
set -euo pipefail

if [[ $# -gt 1 ]]; then
  echo "Usage: test-build-deb-exit-status.sh [build-deb.sh]" >&2
  exit 1
fi

repo_root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
script="${1:-$repo_root/scripts/build-deb.sh}"

if [[ ! -f "$script" ]]; then
  echo "Error: build script not found: $script" >&2
  exit 1
fi

stub_dir="$(mktemp -d)"
out_dir="$(mktemp -d)"
trap 'rm -rf "$stub_dir" "$out_dir"' EXIT

# stub git
cat >"$stub_dir/git" <<'EOF'
#!/usr/bin/env bash
dest="${!#}"; mkdir -p "$dest/debian"; exit 0
EOF
# stub sudo
cat >"$stub_dir/sudo" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
# stub dpkg-buildpackage
cat >"$stub_dir/dpkg-buildpackage" <<'EOF'
#!/usr/bin/env bash
: > "../fake_1.0_amd64.deb"
EOF
chmod +x "$stub_dir/git" "$stub_dir/sudo" "$stub_dir/dpkg-buildpackage"

fail=0

# 1. A successful build must exit 0 and leave a log that says so.
success_log="$out_dir/success.log"
mkdir -p "$out_dir/success-debs"
set +e
PATH="$stub_dir:$PATH" bash "$script" \
  "https://github.com/zitzhen/patchsplit" "$out_dir/success-debs" "$success_log" \
  >/dev/null 2>&1
status=$?
set -e

if (( status != 0 )); then
  echo "FAIL: a successful build exited $status, expected 0" >&2
  fail=1
fi
if ! grep -q '^exit     : 0$' "$success_log" 2>/dev/null; then
  echo "FAIL: the success log does not record 'exit     : 0'" >&2
  fail=1
fi
if ! compgen -G "$out_dir/success-debs/*.deb" >/dev/null; then
  echo "FAIL: no .deb was copied to the output directory" >&2
  fail=1
fi

# 2. A failing build must still exit 1 rather than being masked as success.
failure_log="$out_dir/failure.log"
set +e
bash "$script" "https://example.com/not-github" "$out_dir/failure-debs" "$failure_log" \
  >/dev/null 2>&1
status=$?
set -e

if (( status != 1 )); then
  echo "FAIL: an invalid URL exited $status, expected 1" >&2
  fail=1
fi
if ! grep -q '^exit     : 1$' "$failure_log" 2>/dev/null; then
  echo "FAIL: the failure log does not record 'exit     : 1'" >&2
  fail=1
fi

# 3. The cleanup trap must still remove the scratch directory.
before="$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'tmp.*' -type d 2>/dev/null | wc -l)"
PATH="$stub_dir:$PATH" bash "$script" \
  "https://github.com/zitzhen/patchsplit" "$out_dir/leak-debs" "$out_dir/leak.log" \
  >/dev/null 2>&1 || true
after="$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'tmp.*' -type d 2>/dev/null | wc -l)"
if (( after > before )); then
  echo "FAIL: the cleanup trap leaked a temporary directory ($before -> $after)" >&2
  fail=1
fi

# 4. Target architecture argument collects both <arch> and all .deb outputs.
cat >"$stub_dir/dpkg-buildpackage" <<'EOF'
#!/usr/bin/env bash
: > "../fake_1.0_arm64.deb"
: > "../fake-data_1.0_all.deb"
EOF
chmod +x "$stub_dir/dpkg-buildpackage"
mkdir -p "$out_dir/arm64-debs"
arm64_log="$out_dir/arm64.log"
if ! PATH="$stub_dir:$PATH" bash "$script" \
     "https://github.com/zitzhen/patchsplit" "$out_dir/arm64-debs" "$arm64_log" "" "arm64" \
     >/dev/null 2>&1; then
  echo "FAIL: arm64 build should succeed" >&2
  fail=1
fi
if [[ ! -f "$out_dir/arm64-debs/fake_1.0_arm64.deb" || ! -f "$out_dir/arm64-debs/fake-data_1.0_all.deb" ]]; then
  echo "FAIL: arm64 build must collect both _arm64.deb and _all.deb" >&2
  fail=1
fi
if ! grep -q '^arch     : arm64$' "$arm64_log" 2>/dev/null; then
  echo "FAIL: arm64 log must record 'arch     : arm64'" >&2
  fail=1
fi

if (( fail != 0 )); then
  exit 1
fi

echo "PASS: build-deb.sh reports success, failure and cleanup correctly"
