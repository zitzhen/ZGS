# ZGS — ZIT General Software Source

**ZGS** (ZIT General Software Source) is a general-purpose Debian software
repository maintained by ZIT Studio. It automatically builds `amd64` `.deb`
packages from upstream GitHub projects, signs them, and publishes them as an
`apt` repository hosted at <https://apt-general.zitzhen.cn>.

## Relationship to zhento-Software-Source / kzhento-Software-Source

ZGS came after [zhento-Software-Source](https://github.com/zitzhen/zhento-Software-Source)
and [kzhento-Software-Source](https://github.com/zitzhen/kzhento-Software-Source),
and **reuses the vast majority of their code** (the build scripts, CI workflows,
publishing process, and signing mechanism are essentially identical).

Unlike the first two, which target ZhenTo (and its derivative distributions),
ZGS is a **general-purpose** software repository:

> **It is not limited to use within ZhenTo — it works on every Debian-based
> distribution** (Debian, Ubuntu, Linux Mint, Deepin, UOS, Kali, and all manner
> of Debian/Ubuntu derivatives).

In other words, any Debian-based system can add this repository and install its
software, provided the architecture and dependency requirements are met.

## How it works

The repository is driven by a `Software.list` manifest file, with each line
pointing to an upstream GitHub repository that contains a `debian/` packaging
directory. A manually triggered GitHub Actions workflow:

1. Parses `Software.list` and produces a build matrix;
2. Clones each upstream repository, installs its build dependencies with
   `mk-build-deps`, and runs `dpkg-buildpackage -b -us -uc` to produce `amd64`
   binary packages;
3. Generates the apt indexes and `Release` metadata with
   `dpkg-scanpackages` / `apt-ftparchive`;
4. Signs `InRelease` / `Release.gpg` with the GPG private key and exports the
   public key;
5. Generates a browsable `index.html` for the repository root and every
   subdirectory, so <https://apt-general.zitzhen.cn> can be explored in a
   browser like an Apache directory listing;
6. Writes the log of every package build to `/log/<owner>-<repo>.log` and
   publishes it next to the packages (see [Build logs](#build-logs));
7. Syncs the repository to Cloudflare R2 via `aws s3 sync` for `apt` to fetch.
   The `index.html` files are uploaded separately with a `text/html` content
   type, the logs with `text/plain`, and both with a short `max-age`, so
   browsers render them instead of downloading them.

## Repository layout

```
ZGS/
├── Software.list                 # Upstream software manifest (one GitHub repo URL per line)
├── scripts/
│   ├── parse-software-list.sh   # Parses the manifest, emits the build-matrix JSON
│   ├── diff-software-list.sh    # Computes repositories newly added since a base revision
│   ├── build-deb.sh             # Builds an amd64 .deb from an upstream repository
│   ├── publish-repo.sh          # Assembles, signs, and exports the apt metadata
│   ├── collect-logs.sh          # Copies build logs into the staged /log/ directory
│   ├── log-file-name.sh         # Derives the published log name from a repo URL
│   ├── generate-index.sh        # Writes browsable index.html files for the tree
│   └── test-workflow-build-step.sh  # Runs a workflow run: block under bash
├── .github/workflows/           # Build-check and publish CI
├── .githooks/                   # Versioned Git hooks for DCO sign-off
├── CONTRIBUTING.md              # Contribution guide
└── LICENSE                      # AGPL-3.0-only
```

## Quick start

### Add this repository

On any Debian-based distribution, import the signing key and add the source:

```bash
# Import the repository signing key
sudo curl -fsSL https://apt-general.zitzhen.cn/apt-key.asc | sudo gpg --dearmor \
  -o /etc/apt/trusted.gpg.d/zgs.gpg

# Add the repository source (works across Debian-family distributions)
echo "deb https://apt-general.zitzhen.cn stable main" \
  | sudo tee /etc/apt/sources.list.d/zgs.list

# Update and install
sudo apt-get update
sudo apt-get install <package-name>
```

> The repository currently publishes packages for the `amd64` architecture,
> the `stable` suite, and the `main` component only.

### Browse the repository

Open <https://apt-general.zitzhen.cn> in a browser: the root and every
subdirectory (`pool/`, `dists/stable/`, `log/`, ...) expose a generated
`index.html` that lists files and folders with sizes and modification times.

### Build and validate locally

On a Debian/Ubuntu environment (CI runs on `ubuntu-latest`), install the
dependencies and try a build:

```bash
sudo apt-get update
sudo apt-get install -y git devscripts equivs dpkg-dev gnupg apt-utils

# Validate the manifest
./scripts/parse-software-list.sh Software.list

# Try building a specific upstream repository (log is optional)
./scripts/build-deb.sh https://github.com/zitzhen/patchsplit /tmp/debs /tmp/logs/patchsplit.log
```

## Build logs

Every package build writes its complete output to a log file, published in
plain text under `/log/`:

```
https://apt-general.zitzhen.cn/log/
https://apt-general.zitzhen.cn/log/zitzhen-patchsplit.log
```

- The file name is `<owner>-<repo>.log`, derived from the `Software.list` URL
  (`https://github.com/zitzhen/patchsplit` → `zitzhen-patchsplit.log`).
- Each log starts with the upstream URL, start time, runner and commit, and ends
  with the finish time and the build's exit status, so a failed build is
  diagnosable without opening the Actions run.
- `scripts/build-deb.sh` takes an optional third argument for the log path. When
  it is omitted, nothing is written; the build behaves exactly as before.
- The logs are staged into the repository tree before `publish-repo.sh`
  generates the indexes, so `log/` appears in the root listing at
  <https://apt-general.zitzhen.cn> alongside `dists/` and `pool/`. Staging them
  after the index was generated left `log/` reachable by URL but missing from the
  listing.
- Logs are overwritten on every publish run and are served with
  `Cache-Control: no-cache`.
- Logs are public. Never let a build print secrets (tokens, credentials) into
  them; the workflow only publishes what the build itself wrote.

## Adding software

Append a GitHub repository URL (containing a `debian/` directory) to
`Software.list`, one per line, and open a pull request. After merging, a
maintainer manually triggers the **Publish apt repository to R2** workflow to
publish. See [CONTRIBUTING.md](CONTRIBUTING.md) for details.

Manifest rules (enforced by `scripts/parse-software-list.sh`):

- One HTTPS GitHub repository URL per line, e.g.
  `https://github.com/zitzhen/patchsplit`;
- A trailing `.git` or `/` is accepted and normalized;
- Blank lines and lines starting with `#` are ignored; inline `#` comments are
  stripped;
- Duplicate URLs are ignored (a warning is printed);
- The upstream repository **must** contain a valid `debian/` directory and
  produce an `amd64` `.deb`.

## License and contributing

This project is released under [AGPL-3.0-only](LICENSE). All commits must follow
the DCO (`Signed-off-by` trailer); enable the versioned hooks after cloning to
add the sign-off automatically:

```bash
git config core.hooksPath .githooks
```

Contributions via issues and pull requests are welcome; see
[CONTRIBUTING.md](CONTRIBUTING.md).
