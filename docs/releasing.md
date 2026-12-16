# Releasing ford

The repository is hosted at [Marukohe/ford](https://github.com/Marukohe/ford). CI runs on pushes to main and pull
requests; pushing a version tag triggers the release workflow. Check [Actions](https://github.com/Marukohe/ford/actions)
for hosted validation results and [Releases](https://github.com/Marukohe/ford/releases) for published downloads.

## One-Time Setup

For a fresh local checkout without a remote, connect it to the GitHub repository and push the main branch:

```bash
git remote add origin git@github.com:Marukohe/ford.git
git push -u origin main
```

Enable GitHub Actions if repository or organization settings require it. The workflow uses GitHub's built-in token;
no personal access token or release secret is required. Only the publishing job requests `contents: write`.

CI runs on pushes to main and pull requests. It checks formatting, Clippy, Cargo tests, and release helpers on four
native runners. Linux runners also run the isolated real SSH checks. The release workflow calls the same CI before
building release archives.

## Installer

The `scripts/install.sh` script downloads compiled release archives. It reads the latest release's `SHA256SUMS`
through GitHub's stable download URL, selects the native target, then downloads that exact version's archive. A
specific version can be selected with `--version v0.5.5`. It does not use the GitHub API or require Rust on the user's
machine. See
[GitHub's release links](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases).

Linux defaults to static musl on both architectures. `--libc musl` requires that variant; `--libc gnu` explicitly
selects GNU. Automatic mode falls back to GNU with a compatibility notice only when an older release has no musl
entry in its manifest. A corrupt or missing musl download is an error, never a reason to fall back.

The script verifies the checksum and runs `ford --version` before replacing an existing executable. Its default
destination is `~/.local/bin`, with an optional absolute `--bin-dir`. It writes a PATH loader to
`~/.local/share/ford/env` and adds it once to the relevant shell startup files. Bash configures `.bashrc` and the
active login profile; zsh configures `.zshrc` under `$ZDOTDIR` or `$HOME`. `--no-modify-path` leaves startup files
alone. The installer prints a source command for the current terminal, since a child process cannot change its
parent's environment. Users can run that command or open a new terminal after installing.

The CLI embeds this installer for `ford update`. `--resolve-version` fetches only the selected release tag;
`--update` installs a verified binary without writing PATH loaders or shell startup files. The CLI compares versions
before installing and pins the resolved tag, so a changing latest release cannot mix versions. Updater tests use
isolated downloads and installation directories and run with `cargo test` on all four native CI platforms.

Publish `scripts/install.sh` on `main` before advertising the raw GitHub installer URL. Publish a release
before downloads can succeed. Keep archive names and `SHA256SUMS` compatible with the installer when changing assets.
CI tests the installer on all four native runners using isolated homes, controlled downloads, and real checksum tools:

```bash
sh -n scripts/install.sh
python3 -m unittest discover -s scripts -p 'test_install.py' -v
```

For a specific version or installation directory, run the script with options:

```bash
sh scripts/install.sh --version v0.5.5 --bin-dir "$HOME/bin"
```

## Publish a Release

`Cargo.toml` and `Cargo.lock` currently identify version 0.5.5. Its release notes are in CHANGELOG.md.
Review that entry, commit any edits, and push the branch before the tag:

```bash
python3 scripts/release.py check-version v0.5.5
python3 scripts/release.py notes v0.5.5 --output target/release-notes.md
cat target/release-notes.md

git push origin main
git tag -a v0.5.5 -m "Release v0.5.5"
git push origin v0.5.5
```

Pushing the tag triggers CI, builds, notes, checksums, and publication. A tag must exactly match `v` followed by the
Cargo package version. Prerelease versions such as `0.5.5-rc.1` are published as prereleases and are not marked latest.
Do not move an existing published tag to a different commit; prepare a new version instead.

## Release Assets

Each release has six CLI archives, the macOS app disk image, and SHA256SUMS:

```text
ford-v0.5.5-x86_64-unknown-linux-gnu.tar.gz
ford-v0.5.5-aarch64-unknown-linux-gnu.tar.gz
ford-v0.5.5-x86_64-unknown-linux-musl.tar.gz
ford-v0.5.5-aarch64-unknown-linux-musl.tar.gz
ford-v0.5.5-x86_64-apple-darwin.tar.gz
ford-v0.5.5-aarch64-apple-darwin.tar.gz
ford-v0.5.5-macos-arm64.dmg
SHA256SUMS
```

The installer and `ford update` select only `.tar.gz` CLI archives, so the disk image line in SHA256SUMS does not
affect them. The Mac app's updater reads the same manifest and requires exactly one `ford-vX.Y.Z-macos-arm64.dmg`
line; keep that name and the `ford.app` layout inside the image, or installed apps can no longer update themselves.

Every archive contains `ford`, README.md, CHANGELOG.md, and the linked documentation under `docs/`. The executable is
built and smoke-tested on a runner of the matching architecture. Linux musl builds use Rust's bundled linker and
static C runtime; packaging rejects ELF interpreters and shared-library dependencies. Musl builds also run the Rust
suite and isolated SSH checks. GNU archives still use system glibc: x86_64 builds use Ubuntu 22.04 and ARM64 builds use
Ubuntu 24.04. macOS builds use macOS 15 runners. System OpenSSH remains a runtime requirement.

Artifacts, downloaded tools, package previews, and generated notes stay under `target/`, outside Git history.
The publishing job requires all six exact archive names and the disk image before writing the checksum manifest,
so incomplete or mixed versions fail before release creation. An existing GitHub Release is not overwritten by a
rerun.

Users can verify an individual downloaded archive using its line in SHA256SUMS, then extract it:

```bash
# Linux; when all six archives are present
sha256sum --check SHA256SUMS

# macOS equivalent
shasum -a 256 --check SHA256SUMS

tar -xzf ford-v0.5.5-x86_64-unknown-linux-gnu.tar.gz
./ford --version
```

## macOS App Disk Image

The release workflow's `macos-app` job runs on a `macos-26` runner. It builds `ford.app` with
`scripts/build-macos-app.sh`, which bundles a release build of the CLI. Then
`scripts/release.py app-dmg` checks the bundle before creating the disk image: the Info.plist version must match
the tag, the bundled CLI must report the same version, both executables must be arm64 only, and the signature must
verify. The image contains `ford.app` and an Applications shortcut, and passes `hdiutil verify`.

The app requires macOS 26, so the image targets Apple silicon only. Intel Macs can use the
`x86_64-apple-darwin` CLI archive.

### Signing and notarization

Releases are signed with the project's self-signed certificate, `macos/signing-certificate.pem`. macOS then identifies
the app by its bundle identifier and that certificate instead of by the hash of one build, so privacy permissions such
as Full Disk Access can carry over to the next release. Two repository secrets hold the private key
(Settings > Secrets and variables > Actions):

- `MACOS_SELF_SIGNED_P12`: base64 of the certificate and private key as `.p12`.
- `MACOS_SELF_SIGNED_P12_PASSWORD`: the password of that `.p12`.

`scripts/import-signing-certificate.sh` imports them into a temporary keychain and fails if they are missing or do not
match the committed certificate; the release then stops rather than falling back to an ad hoc signature. Keep an
offline backup of the key: a lost or replaced key means a new identity, and every user must grant permissions again.
Anyone holding the key can sign an app that macOS accepts as ford, with the permissions users gave it.

Self-signing does not satisfy Gatekeeper, so the workflow appends a release note explaining how to allow the first
launch. For a notarized image, an Apple Developer Program membership is required. Switching to it also changes the
app's identity once. Add these repository secrets, which take precedence over the self-signed certificate:

- `MACOS_DEVELOPER_ID_P12`: base64 of a "Developer ID Application" certificate and private key exported as `.p12`
  (`base64 -i developer-id.p12 | pbcopy`).
- `MACOS_DEVELOPER_ID_P12_PASSWORD`: the export password of that `.p12`.
- `MACOS_SIGNING_IDENTITY`: the identity name, such as `Developer ID Application: Name (TEAMID)`.
- `APPLE_ID`, `APPLE_TEAM_ID`, and `APPLE_APP_PASSWORD`: an Apple ID, its team ID, and an app-specific password for
  `notarytool`.

With a Developer ID certificate present, the job imports it into a temporary keychain. It signs the CLI and app with
the hardened runtime and a secure timestamp, then signs the image. The image is submitted to Apple's notary service
and stapled, and the job checks it with `spctl`. Missing notarization secrets, a rejected submission, or a failed
check stop the release; an image signed with a Developer ID is never published without notarization.

Preview the image locally without signing (the tag must match Cargo.toml):

```bash
sh scripts/build-macos-app.sh
python3 scripts/release.py app-dmg v0.5.5 --output target/dist
hdiutil attach -readonly -nobrowse target/dist/ford-v0.5.5-macos-arm64.dmg
```

## Future Release Notes

Use meaningful Conventional Commit subjects. `cliff.toml` groups them into Added, Fixed, Performance, Changed,
Documentation, Build and Maintenance, and Other. Breaking changes receive an explicit marker. Examples:

```text
feat: add automatic reconnect with bounded retries
fix: release all owned listeners before confirming close
perf: reduce session-list overhead
feat!: change the port-mapping syntax
```

Install the same git-cliff version used by CI when preparing the next changelog:

```bash
cargo install git-cliff --version 2.13.0 --locked
```

To prepare 0.5.6:

1. Update `package.version` in Cargo.toml to `0.5.6`.
2. Run `cargo check` to update the root package version in Cargo.lock.
3. Generate only the new entry, preserving previously curated release history:

   ```bash
   git-cliff --config cliff.toml --unreleased --tag v0.5.6 --prepend CHANGELOG.md
   ```

4. Review the generated entry and edit it for users. Commit the version files and changelog:

   ```bash
   git add Cargo.toml Cargo.lock CHANGELOG.md
   git commit -m "chore(release): prepare v0.5.6"
   git push origin main
   git tag -a v0.5.6 -m "Release v0.5.6"
   git push origin v0.5.6
   ```

The release workflow extracts the matching CHANGELOG.md section, preserving edits. If no matching section exists,
it generates notes for the current tag with git-cliff using the complete fetched history. It refuses empty notes.
Avoid regenerating the entire changelog with `--output CHANGELOG.md` when preserving curated historical entries.

## Local Packaging Preview

Run the native build and helpers without creating a tag or contacting GitHub. This example uses Linux x86_64:

```bash
cargo build --release --locked --target x86_64-unknown-linux-gnu
python3 scripts/release.py package v0.5.5 x86_64-unknown-linux-gnu --output target/dist
python3 scripts/release.py checksums v0.5.5 --directory target/dist --target x86_64-unknown-linux-gnu
tar -tzf target/dist/ford-v0.5.5-x86_64-unknown-linux-gnu.tar.gz
python3 -m unittest discover -s scripts -p 'test_release.py' -v
```

For a static Linux preview, first run `rustup target add x86_64-unknown-linux-musl`, then substitute that target in
the build and package commands. The repository enables static linking through Rust's bundled linker; no musl C
compiler is needed for the current dependencies. `readelf` is required to validate musl packages.

Use the target matching your native architecture. Same-architecture GNU hosts can package musl builds.
The helper rejects a mismatched host, dynamically linked musl binary, stale executable version,
unsupported target, incomplete asset set, or tag/package version mismatch.

Local checks do not establish native macOS or Linux ARM64 correctness; use the corresponding hosted job results when
assessing those platforms.

## References

- [GitHub release CLI](https://cli.github.com/manual/gh_release_create)
- [GitHub-hosted runner labels](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)
- [git-cliff examples, including prepend](https://git-cliff.org/docs/usage/examples/)
