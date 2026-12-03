#!/usr/bin/env python3
"""Validate release versions, package native binaries, and prepare notes and checksums."""

import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tarfile
import tempfile


ROOT = Path(__file__).resolve().parent.parent
TARGETS = (
    "x86_64-unknown-linux-gnu",
    "aarch64-unknown-linux-gnu",
    "x86_64-apple-darwin",
    "aarch64-apple-darwin",
    "x86_64-unknown-linux-musl",
    "aarch64-unknown-linux-musl",
)


def cargo_version():
    output = subprocess.run(
        ["cargo", "metadata", "--no-deps", "--locked", "--format-version", "1"],
        cwd=ROOT, check=True, capture_output=True, text=True,
    )
    packages = json.loads(output.stdout)["packages"]
    return next(package["version"] for package in packages if Path(package["manifest_path"]) == ROOT / "Cargo.toml")


def check_version(tag, version):
    if tag != f"v{version}":
        raise ValueError(f"tag {tag!r} must match Cargo.toml version: v{version}")
    return {"version": version, "prerelease": "-" in version.split("+", 1)[0]}


def changelog_notes(text, version):
    sections = list(re.finditer(r"^## \[([^\]]+)\].*$", text, re.MULTILINE))
    for index, section in enumerate(sections):
        if section.group(1) == version:
            end = sections[index + 1].start() if index + 1 < len(sections) else len(text)
            notes = text[section.end():end].strip()
            if not notes:
                raise ValueError(f"empty changelog section for {version}")
            return notes + "\n"
    return None


def archive_name(tag, target):
    if target not in TARGETS:
        raise ValueError(f"unsupported release target: {target}")
    return f"ford-{tag}-{target}.tar.gz"


def app_dmg_name(tag):
    """The macOS menu bar app disk image; it bundles the CLI and is built for Apple silicon."""
    return f"ford-{tag}-macos-arm64.dmg"


def check_app_info(info, version):
    """Rejects an app bundle whose Info.plist does not describe this release."""
    for key in ("CFBundleShortVersionString", "CFBundleVersion"):
        if info.get(key) != version:
            raise ValueError(f"app {key} is {info.get(key)!r}, expected {version!r}")
    if info.get("CFBundleExecutable") != "FordBar" or info.get("LSUIElement") is not True:
        raise ValueError("app Info.plist must launch FordBar as a menu bar (LSUIElement) app")
    if info.get("CFBundleIconName") != "AppIcon" or info.get("CFBundleIconFile") != "AppIcon":
        raise ValueError("app Info.plist must name the compiled AppIcon")


def package_app(tag, version, app, output, identity=None):
    """Verifies a built ford.app and wraps it in a compressed disk image with an Applications shortcut."""
    with (app / "Contents/Info.plist").open("rb") as source:
        check_app_info(plistlib.load(source), version)
    for resource in ("Assets.car", "AppIcon.icns"):
        if not (app / "Contents/Resources" / resource).is_file():
            raise ValueError(f"app bundle is missing its icon resource {resource}")
    executables = [app / "Contents/MacOS/FordBar", app / "Contents/MacOS/ford"]
    for executable in executables:
        archs = subprocess.run(["lipo", "-archs", str(executable)], check=True, capture_output=True,
                               text=True).stdout.split()
        if archs != ["arm64"]:
            raise ValueError(f"{executable.name} must be built for arm64 only, found {archs}")
    actual = subprocess.run([str(executables[1]), "--version"], check=True, capture_output=True,
                            text=True).stdout.strip()
    if actual != f"ford {version}":
        raise ValueError(f"bundled CLI version mismatch: {actual!r}")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    output.mkdir(parents=True, exist_ok=True)
    destination = output / app_dmg_name(tag)
    with tempfile.TemporaryDirectory(dir=output) as temp:
        staging = Path(temp) / "staging"
        staging.mkdir(mode=0o755)
        staging.chmod(0o755)
        subprocess.run(["ditto", str(app), str(staging / "ford.app")], check=True)
        # Normalize modes so the image does not inherit the builder's umask; modes are not part of the signature.
        subprocess.run(["chmod", "-R", "u+rwX,go+rX,go-w", str(staging / "ford.app")], check=True)
        (staging / "Applications").symlink_to("/Applications")
        image = Path(temp) / destination.name
        subprocess.run(["hdiutil", "create", "-quiet", "-volname", f"ford {version}", "-srcfolder", str(staging),
                        "-fs", "HFS+", "-format", "UDZO", "-imagekey", "zlib-level=9", str(image)], check=True)
        if identity:
            subprocess.run(["codesign", "--force", "--timestamp", "--sign", identity, str(image)], check=True)
        subprocess.run(["hdiutil", "verify", "-quiet", str(image)], check=True)
        image.chmod(0o644)
        os.replace(image, destination)
    return destination


def native_target(host, target):
    return host == target or (target.endswith("-linux-musl") and host == target.removesuffix("musl") + "gnu")


def verify_static(binary):
    for option, forbidden in [("-lW", r"\bINTERP\b"), ("-dW", r"\(NEEDED\)")]:
        output = subprocess.run(["readelf", option, str(binary)], check=True, capture_output=True,
                                text=True, env=dict(os.environ, LC_ALL="C")).stdout
        if re.search(forbidden, output):
            raise ValueError("musl release must be statically linked, without an interpreter or shared libraries")


def package(tag, version, target, output):
    name = archive_name(tag, target)
    host = subprocess.run(["rustc", "-vV"], cwd=ROOT, check=True, capture_output=True, text=True).stdout
    host_target = next(line.removeprefix("host: ") for line in host.splitlines() if line.startswith("host: "))
    if not native_target(host_target, target):
        raise ValueError("release packaging requires a native build; refusing to mislabel the current host")
    binary = ROOT / "target" / target / "release" / "ford"
    if target.endswith("-linux-musl"):
        verify_static(binary)
    actual = subprocess.run([str(binary), "--version"], check=True, capture_output=True, text=True).stdout.strip()
    if actual != f"ford {version}":
        raise ValueError(f"binary version mismatch: {actual!r}")
    subprocess.run([str(binary), "--help"], check=True, stdout=subprocess.DEVNULL)
    timestamp = int(subprocess.run(["git", "show", "-s", "--format=%ct", "HEAD"], cwd=ROOT,
                                   check=True, capture_output=True, text=True).stdout.strip())
    output.mkdir(parents=True, exist_ok=True)
    files = [(binary, "ford"), (ROOT / "README.md", "README.md"), (ROOT / "CHANGELOG.md", "CHANGELOG.md")]
    files.extend((path, f"docs/{path.name}") for path in sorted((ROOT / "docs").glob("*.md")))
    with tempfile.NamedTemporaryFile(dir=output, delete=False) as temporary:
        temp_path = Path(temporary.name)
    try:
        with temp_path.open("wb") as raw, gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0) as compressed:
            with tarfile.open(fileobj=compressed, mode="w") as archive:
                for path, filename in files:
                    info = archive.gettarinfo(str(path), arcname=filename)
                    info.uid = info.gid = 0
                    info.uname = info.gname = ""
                    info.mode = 0o755 if filename == "ford" else 0o644
                    info.mtime = timestamp
                    with path.open("rb") as source:
                        archive.addfile(info, source)
        destination = output / name
        os.replace(temp_path, destination)
        return destination
    finally:
        temp_path.unlink(missing_ok=True)


def checksums(tag, directory, targets=TARGETS, app=True):
    expected = {archive_name(tag, target) for target in targets}
    if app:
        expected.add(app_dmg_name(tag))
    found = {path.name for path in directory.iterdir() if path.name != "SHA256SUMS"}
    if found != expected:
        raise ValueError(
            f"release asset mismatch; missing={sorted(expected - found)}, unexpected={sorted(found - expected)}"
        )
    lines = []
    for name in sorted(expected):
        digest = hashlib.sha256()
        with (directory / name).open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
        lines.append(f"{digest.hexdigest()}  {name}\n")
    manifest = directory / "SHA256SUMS"
    manifest.write_text("".join(lines))
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    version_parser = commands.add_parser("check-version")
    version_parser.add_argument("tag")
    version_parser.add_argument("--github-output", type=Path)
    package_parser = commands.add_parser("package")
    package_parser.add_argument("tag")
    package_parser.add_argument("target", choices=TARGETS)
    package_parser.add_argument("--output", type=Path, default=ROOT / "target/dist")
    app_parser = commands.add_parser("app-dmg", help="package a built ford.app as a disk image")
    app_parser.add_argument("tag")
    app_parser.add_argument("--app", type=Path, default=ROOT / "target/macos/ford.app")
    app_parser.add_argument("--output", type=Path, default=ROOT / "target/dist")
    app_parser.add_argument("--sign", metavar="IDENTITY", help="Developer ID identity for signing the disk image")
    notes_parser = commands.add_parser("notes")
    notes_parser.add_argument("tag")
    notes_parser.add_argument("--output", type=Path, required=True)
    sums_parser = commands.add_parser("checksums")
    sums_parser.add_argument("tag")
    sums_parser.add_argument("--directory", type=Path, default=ROOT / "target/dist")
    sums_parser.add_argument(
        "--target", action="append", choices=TARGETS, help="limit local checks to specified targets"
    )
    sums_parser.add_argument("--app", action="store_true", help="with --target, also require the macOS app image")
    args = parser.parse_args()
    version = cargo_version()
    info = check_version(args.tag, version)
    if args.command == "check-version":
        if args.github_output:
            with args.github_output.open("a") as output:
                output.write(f"version={version}\nprerelease={str(info['prerelease']).lower()}\n")
        print(json.dumps(info))
    elif args.command == "package":
        print(package(args.tag, version, args.target, args.output))
    elif args.command == "checksums":
        print(checksums(args.tag, args.directory, args.target or TARGETS, app=args.app or not args.target))
    elif args.command == "app-dmg":
        print(package_app(args.tag, version, args.app, args.output, args.sign))
    elif args.command == "notes":
        notes = changelog_notes((ROOT / "CHANGELOG.md").read_text(), version)
        if notes is None:
            notes = subprocess.run(
                ["git-cliff", "--config", str(ROOT / "cliff.toml"), "--current", "--strip", "header"],
                cwd=ROOT, check=True, capture_output=True, text=True,
            ).stdout
        if not notes.strip():
            raise ValueError("refusing to publish empty release notes")
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(notes)
        print(args.output)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"release: {error}") from error
