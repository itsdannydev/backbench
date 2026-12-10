#!/usr/bin/env python3
"""Prepare a GitHub release for the in-app updater.

Run from the app folder AFTER `flutter build apk --release --split-per-abi`:

    python3 tool/make_release.py --notes "New icon\nBuzz gives +5s"

It reads the version from pubspec.yaml and the repo from
lib/update/update_config.dart, then writes build/release/v<version>/ with:
  - the APKs, renamed backbench-<version>-<abi>.apk
  - version.json, which the app downloads to find the update
and prints the release notes' download table (links and sizes) and the
`gh release create` command that uploads them.
It only reads files and writes into build/release; it builds nothing.
"""
import argparse
import hashlib
import json
import re
import shutil
import sys
from pathlib import Path

APP = Path(__file__).resolve().parent.parent
APK_DIR = APP / "build/app/outputs/flutter-apk"
ABIS = ["arm64-v8a", "armeabi-v7a", "x86_64"]
# Download-table rows in release-notes/, in order: (abi, device, processor).
TABLE = [
    ("arm64-v8a", "**Most phones today**", "64-bit (ARM)"),
    ("armeabi-v7a", "Old phones", "32-bit (ARM)"),
    ("x86_64", "Emulators and PCs (Chromebooks, Android on PC)", "64-bit (x86)"),
    ("universal", "Any device: works everywhere, but larger", "All of the above"),
]


def mb(size):
    """Size as GitHub shows it on a release page (MiB, 1 decimal)."""
    return f"{size / 1048576:.1f} MB"


def fail(msg):
    sys.exit(f"error: {msg}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--notes", default="", help='What changed. Use "\\n" for new lines.')
    args = ap.parse_args()
    notes = args.notes.replace("\\n", "\n").strip()

    pub = (APP / "pubspec.yaml").read_text()
    m = re.search(r"^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$", pub, re.M)
    if not m:
        fail("pubspec.yaml needs a version like 1.0.1+2")
    version, build = m.group(1), int(m.group(2))
    if not 0 < build < 1000:
        fail("the build number (after +) must be 1-999")

    cfg = (APP / "lib/update/update_config.dart").read_text()
    r = re.search(r"^const updateRepo = '([^']*)';", cfg, re.M)
    repo = r.group(1) if r else ""
    if not re.fullmatch(r"[\w.-]+/[\w.-]+", repo):
        fail("set updateRepo in lib/update/update_config.dart to 'owner/repo'")

    tag = f"v{version}"
    out = APP / "build/release" / tag
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)

    sources = {abi: APK_DIR / f"app-{abi}-release.apk" for abi in ABIS}
    sources["universal"] = APK_DIR / "app-release.apk"
    apks = {}
    for abi, src in sources.items():
        if not src.exists():
            continue
        name = f"backbench-{version}-{abi}.apk"
        shutil.copy2(src, out / name)
        data = src.read_bytes()
        apks[abi] = {
            "url": f"https://github.com/{repo}/releases/download/{tag}/{name}",
            "sha256": hashlib.sha256(data).hexdigest(),
            "size": len(data),
        }
        print(f"  {name}  {mb(len(data))}")
    if not apks:
        fail(f"no release APKs in {APK_DIR}; build them first")

    manifest = {"version": version, "build": build, "notes": notes, "apks": apks}
    (out / "version.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"  version.json  (version {version}, build {build})")

    print(f"\nDownload table for release-notes/{tag}.md:\n")
    print("| Device | Processor | APK | Size |")
    print("|---|---|---|---|")
    for abi, device, cpu in TABLE:
        if abi in apks:
            a = apks[abi]
            name = a["url"].rsplit("/", 1)[1]
            print(f"| {device} | {cpu} | [`{name}`]({a['url']}) | {mb(a['size'])} |")

    files = " ".join(str(p.relative_to(APP)) for p in sorted(out.iterdir()))
    print(f"\nWrote {out.relative_to(APP)}/. Upload with:\n")
    print(f'  gh release create {tag} --repo {repo} --title "{version}" \\')
    print(f"    --notes-file - {files} <<'EOF'\n{notes or version}\nEOF")
    print("\nOr create the release on github.com and attach every file above.")


if __name__ == "__main__":
    main()
