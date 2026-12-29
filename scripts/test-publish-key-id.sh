#!/usr/bin/env bash
# Regression test for the signing key the publish job uses.
#
# The workflow once carried a fallback key ID borrowed from
# zhento-Software-Source (3B3101…), a different repository that signs with its
# own key. ZGS signs with 00FEFC30…. A wrong key ID must fail the publish loudly
# instead of signing the index with a key that apt-key.asc cannot vouch for, so
# the tests below pin both guards: the workflow has no baked-in fingerprint, and
# publish-repo.sh rejects a key it cannot resolve or that signs something else.
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
publish="$repo_root/scripts/publish-repo.sh"
workflow="$repo_root/.github/workflows/publish-apt.yml"

for path in "$publish" "$workflow"; do
  [[ -f "$path" ]] || { echo "Error: missing $path" >&2; exit 1; }
done

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# --- the workflow must not bake a key ID in -------------------------------

# A 40-hex-digit literal in the workflow is a fingerprint someone will forget to
# update. The key ID belongs in the repository variable, as for the URL.
if matches="$(grep -nE '[0-9A-Fa-f]{40}' "$workflow")"; then
  printf '%s\n' "$matches" >&2
  fail "the workflow must not contain a hard-coded key fingerprint"
fi

grep -q 'APT_GPG_KEY_ID: \${{ vars.APT_GPG_KEY_ID }}' "$workflow" \
  || fail "APT_GPG_KEY_ID must come from the repository variable with no fallback"

# The variable is only meaningful if a missing value is an explicit error, not
# an empty argument to gpg ("invalid user ID").
grep -q '${APT_GPG_KEY_ID:?' "$workflow" \
  || fail "the import step must reject an empty APT_GPG_KEY_ID"

# --- a usable key: signing, export and the self-check succeed --------------

export GNUPGHOME="$tmp/gnupg"
mkdir -p "$GNUPGHOME"
chmod 700 "$GNUPGHOME"

gpg --batch --pinentry-mode loopback --passphrase '' \
  --quick-gen-key 'ZGS test signer' ed25519 sign 1d >/dev/null 2>&1 \
  || fail "could not create a test signing key"

fpr="$(gpg --batch --with-colons --list-secret-keys \
  | awk -F: '$1 == "fpr" { print $10; exit }')"
[[ -n "$fpr" ]] || fail "could not read the test key fingerprint"

# A minimal artifact set: publish-repo.sh needs at least one .deb to index, and
# apt-ftparchive/dpkg-scanpackages are not required for the guards under test,
# so the tools are stubbed and only the key handling is exercised. The stubs
# must not read stdin: they would then block on an interactive terminal.
stub="$tmp/bin"
mkdir -p "$stub"
for tool in apt-ftparchive dpkg-scanpackages gzip; do
  printf '#!/usr/bin/env bash\nexit 0\n' > "$stub/$tool"
  chmod +x "$stub/$tool"
done

# dpkg-deb is used to read the Package and Architecture fields of each artifact.
cat > "$stub/dpkg-deb" <<'EOF'
#!/usr/bin/env bash
case "${3:-}" in
  Architecture) echo amd64 ;;
  *) echo testpkg ;;
esac
EOF
chmod +x "$stub/dpkg-deb"
mkdir -p "$tmp/packages"
: > "$tmp/packages/testpkg_1.0_amd64.deb"

out="$tmp/repo"
PATH="$stub:$PATH" "$publish" "$tmp/packages" "$out" "$fpr" >"$tmp/ok.log" 2>&1 \
  || { cat "$tmp/ok.log" >&2; fail "publishing with a resolvable key must succeed"; }

test -s "$out/dists/stable/InRelease" || fail "InRelease was not written"
test -s "$out/dists/stable/Release.gpg" || fail "Release.gpg was not written"
test -s "$out/apt-key.asc" || fail "apt-key.asc was not written"

# The exported public key must be the signing key, otherwise clients import one
# key and verify with another.
gpg --batch --with-colons --show-keys "$out/apt-key.asc" 2>/dev/null \
  | awk -F: '$1 == "fpr" { print $10; exit }' | grep -qx "$fpr" \
  || fail "apt-key.asc must export the signing key"

# And the signature must verify against it.
gpg --batch --verify "$out/dists/stable/InRelease" 2>/dev/null \
  || fail "InRelease must verify against the exported key"

# The step must report which key it signed with, so a log records the identity
# even when the run is otherwise unremarkable.
grep -q "Signing InRelease and Release.gpg with $fpr" "$tmp/ok.log" \
  || fail "the signing step must name the fingerprint it used"

# Everything after the signature must still reach the log. Closing the
# passphrase descriptor used to run as `exec 3<&- 2>/dev/null`, and a
# redirection on an `exec` without a command is permanent: stderr stayed closed,
# so the export, the index generation and the final confirmation were silently
# dropped from every successful publish.
grep -q 'Exporting the public key' "$tmp/ok.log" \
  || fail "stderr must stay open after the passphrase descriptor is closed"
grep -q 'Repository staged at' "$tmp/ok.log" \
  || fail "the closing confirmation must reach the log"

# The same with a passphrase, which is the branch that opens (and closes) fd 3.
if ! APT_GPG_PASSPHRASE=unused PATH="$stub:$PATH" \
     "$publish" "$tmp/packages" "$tmp/repo-pass" "$fpr" >"$tmp/pass.log" 2>&1; then
  cat "$tmp/pass.log" >&2
  fail "a publish with a passphrase must succeed"
fi
grep -q 'Exporting the public key' "$tmp/pass.log" \
  || fail "a publish with a passphrase must not close stderr"
grep -q 'Repository staged at' "$tmp/pass.log" \
  || fail "a publish with a passphrase must still log its completion"

# A key that signs with a subkey must pass the same check: the signature names
# the subkey, while the ID resolved above is the primary fingerprint. Signing
# this way is normal for Debian keys, so a guard that only accepted the signing
# fingerprint would break the next key rotation.
sub_home="$tmp/gnupg-sub"
mkdir -p "$sub_home"
chmod 700 "$sub_home"
GNUPGHOME="$sub_home" gpg --batch --pinentry-mode loopback --passphrase '' \
  --quick-gen-key 'ZGS subkey signer <sub@example.com>' ed25519 cert 1d >/dev/null 2>&1 \
  || fail "could not create the subkey test key"
sub_primary="$(GNUPGHOME="$sub_home" gpg --batch --with-colons --list-keys \
  | awk -F: '$1 == "fpr" { print $10; exit }')"
GNUPGHOME="$sub_home" gpg --batch --pinentry-mode loopback --passphrase '' \
  --quick-add-key "$sub_primary" ed25519 sign 1d >/dev/null 2>&1 \
  || fail "could not add a signing subkey"

if ! GNUPGHOME="$sub_home" PATH="$stub:$PATH" \
     "$publish" "$tmp/packages" "$tmp/repo-sub" "$sub_primary" \
     >"$tmp/sub.log" 2>&1; then
  cat "$tmp/sub.log" >&2
  fail "a key that signs with a subkey must be accepted"
fi

# --- a key that cannot be resolved must fail, not sign with something else --

# An ID that matches no secret key: this is the situation the borrowed ZSS
# fingerprint produced on a runner that only holds the ZGS key.
# "--armor --export" of an unknown key exits 0 with no data, so a silent empty
# apt-key.asc must be impossible.
if PATH="$stub:$PATH" "$publish" "$tmp/packages" "$tmp/repo2" \
     'DEADBEEFDEADBEEFDEADBEEFDEADBEEFDEADBEEF' >"$tmp/bad.log" 2>&1; then
  fail "publishing with an unavailable key must fail"
fi
grep -qi 'no secret key matching' "$tmp/bad.log" \
  || fail "the failure must name the unresolvable key ID"
test ! -e "$tmp/repo2/apt-key.asc" \
  || fail "a failed publish must not leave an apt-key.asc behind"

# An empty key ID is rejected before anything is signed.
if PATH="$stub:$PATH" "$publish" "$tmp/packages" "$tmp/repo3" "" \
     >"$tmp/empty.log" 2>&1; then
  fail "publishing with an empty key ID must fail"
fi
grep -qi 'key ID is empty' "$tmp/empty.log" \
  || fail "the empty key ID must be reported as such"

echo "PASS: the publish job signs with the configured key and rejects any other"
