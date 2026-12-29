#!/usr/bin/env bash
# Assemble apt metadata for the stable/main suite across all present
# architectures, sign it and export the key.
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "Usage: publish-repo.sh <artifacts-dir> <publish-root> <gpg-key-id>" >&2
  exit 1
fi

artifacts_dir="$1"
publish_root="$2"
gpg_key_id="$3"

# The key ID has no default in the workflow, and an empty one would reach gpg as
# an empty argument ("invalid user ID"). Reject it up front instead.
if [[ -z "$gpg_key_id" ]]; then
  echo "Error: the GPG key ID is empty; set the APT_GPG_KEY_ID repository variable" >&2
  exit 1
fi

# The secret key must be the one named by the ID. Resolve its fingerprint now so
# the signature produced below can be checked against it: a key ID pointing at
# another repository's key (zhento-Software-Source signs with 3B3101…) would
# otherwise be caught only by apt on the client.
signer_fpr="$(gpg --batch --with-colons --list-secret-keys "$gpg_key_id" 2>/dev/null \
  | awk -F: '$1 == "fpr" { print $10; exit }' || true)"
if [[ -z "$signer_fpr" ]]; then
  echo "Error: no secret key matching '$gpg_key_id' is available for signing" >&2
  exit 1
fi

suite="stable"
component="main"
dists_dir="$publish_root/dists/$suite"

if [[ ! -d "$artifacts_dir" ]]; then
  echo "Error: artifacts directory not found: $artifacts_dir" >&2
  exit 1
fi

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

mkdir -p "$dists_dir/$component" "$publish_root/pool/$component"
rm -f "$dists_dir/Release" "$dists_dir/InRelease" "$dists_dir/Release.gpg"

shopt -s nullglob
debs=("$artifacts_dir"/*.deb)
shopt -u nullglob

if (( ${#debs[@]} == 0 )); then
  echo "Error: no .deb files found in $artifacts_dir" >&2
  exit 1
fi

declare -A seen_archs=()
for deb in "${debs[@]}"; do
  package_name="$(dpkg-deb -f "$deb" Package)"
  package_arch="$(dpkg-deb -f "$deb" Architecture)"
  if [[ -z "$package_name" || -z "$package_arch" ]]; then
    echo "Error: cannot read Package/Architecture fields from $deb" >&2
    exit 1
  fi
  if [[ "$package_arch" != "all" ]]; then
    seen_archs["$package_arch"]=1
  fi
  if [[ "$package_name" == lib* ]]; then
    prefix="${package_name:0:4}"
  else
    prefix="${package_name:0:1}"
  fi
  target_dir="$publish_root/pool/$component/$prefix/$package_name"
  mkdir -p "$target_dir"
  cp -f "$deb" "$target_dir/"
done

# Publish indexes for every binary architecture present in the pool; if only
# Architecture: all packages exist, default to amd64 so the suite stays valid.
if (( ${#seen_archs[@]} == 0 )); then
  archs=(amd64)
else
  mapfile -t archs < <(printf '%s\n' "${!seen_archs[@]}" | sort)
fi
architectures_field="${archs[*]}"

echo "Indexing ${#debs[@]} package(s) for architecture(s): $architectures_field" >&2
(
  cd "$publish_root"
  for arch in "${archs[@]}"; do
    mkdir -p "dists/$suite/$component/binary-$arch"
    dpkg-scanpackages --arch "$arch" "pool/$component" /dev/null \
      > "dists/$suite/$component/binary-$arch/Packages"
    gzip -9c "dists/$suite/$component/binary-$arch/Packages" \
      > "dists/$suite/$component/binary-$arch/Packages.gz"
  done
)

echo "Generating Release metadata" >&2
(
  cd "$publish_root"
  apt-ftparchive \
    -o "APT::FTPArchive::Release::Origin=ZIT Studio" \
    -o "APT::FTPArchive::Release::Label=ZGS" \
    -o "APT::FTPArchive::Release::Suite=$suite" \
    -o "APT::FTPArchive::Release::Codename=$suite" \
    -o "APT::FTPArchive::Release::Architectures=$architectures_field" \
    -o "APT::FTPArchive::Release::Components=$component" \
    -o "APT::FTPArchive::Release::Description=ZGS packages" \
    release "dists/$suite" > "$tmp_dir/Release"
)
cp "$tmp_dir/Release" "$dists_dir/Release"

gpg_args=(--batch --yes --pinentry-mode loopback --local-user "$gpg_key_id")
if [[ -n "${APT_GPG_PASSPHRASE:-}" ]]; then
  exec 3<<<"$APT_GPG_PASSPHRASE"
  gpg_args+=(--passphrase-fd 3)
fi

echo "Signing InRelease and Release.gpg with $signer_fpr" >&2
gpg "${gpg_args[@]}" --clearsign \
  --output "$dists_dir/InRelease" "$dists_dir/Release"
gpg "${gpg_args[@]}" --detach-sign --armor \
  --output "$dists_dir/Release.gpg" "$dists_dir/Release"
# Close only fd 3. The former `exec 3<&- 2>/dev/null || true` closed stderr as
# well, because a redirection on an `exec` without a command is permanent: every
# message after this point (the export, the index generation, the final
# confirmation) was written to /dev/null, which is why a successful publish
# produced no output past the signing line. `2>/dev/null` must not be attached
# to the exec that closes the descriptor.
if [[ -n "${APT_GPG_PASSPHRASE:-}" ]]; then
  exec 3<&-
fi

# The signature must carry the resolved key. gpg itself fails when the requested
# --local-user is unavailable, but without that flag it silently signs with the
# secret key it considers default, and an index signed by an unexpected key is
# rejected by every client. This check makes the identity of the signer a
# property of the published file rather than of how gpg was invoked. Field 12 of
# VALIDSIG is the primary key fingerprint, so a signing subkey still matches the
# primary fingerprint resolved above.
status="$(gpg --batch --status-fd 1 --verify "$dists_dir/InRelease" 2>/dev/null)" || {
  echo "Error: InRelease does not verify; refusing to publish it" >&2
  exit 1
}
signed_fpr="$(printf '%s\n' "$status" \
  | awk '$2 == "VALIDSIG" { print $12; exit }')"
if [[ "$signed_fpr" != "$signer_fpr" ]]; then
  echo "Error: InRelease was signed by '${signed_fpr:-nothing}', expected '$signer_fpr'" >&2
  exit 1
fi

echo "Exporting the public key" >&2
# --export exits 0 and writes an empty file when the key does not exist, which
# used to be published as an empty apt-key.asc.
gpg --batch --yes --armor --export "$signer_fpr" > "$publish_root/apt-key.asc"
if [[ ! -s "$publish_root/apt-key.asc" ]]; then
  echo "Error: exporting the public key $signer_fpr produced no data" >&2
  exit 1
fi
gpg --batch --yes --dearmor --output "$publish_root/apt-key.gpg" "$publish_root/apt-key.asc"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
echo "Generating browsable directory indexes" >&2
"$script_dir/generate-index.sh" "$publish_root" \
  "ZGS · ZIT General Software Source · Generated $(date -u '+%Y-%m-%d %H:%M UTC')"

echo "Repository staged at $publish_root" >&2
