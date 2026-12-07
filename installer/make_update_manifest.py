#!/usr/bin/env python3
"""Write the update manifest (update.json) that the launcher checks.

  python3 installer/make_update_manifest.py --version 1.2.0 --repo owner/repo \
      --tag v1.2.0 --windows dist/Gigvanta-Setup.exe [--macos dist/Gigvanta-macOS.zip]

Download URLs are pinned to the release tag (not "latest") so the version,
size and checksum in the manifest always describe the same file.

The format is unchanged since MicroWork 1.0.0, whose launcher reads the same
keys from .../releases/latest/download/update.json: "version" (newer than its
own, MAJOR.MINOR.PATCH), "windows"/"macos" with "url" (https), "sha256" (64
hex) and "size" (1 byte to 500 MB), and "page" for the download page. Keep the
file name update.json and these keys so 1.0.0 installs can still update.
"""
import argparse
import datetime
import hashlib
import json
import pathlib
import re


def asset(path: pathlib.Path, base: str) -> dict:
    data = path.read_bytes()
    return {
        "url": f"{base}/{path.name}",
        "sha256": hashlib.sha256(data).hexdigest(),
        "size": len(data),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--version", required=True)
    ap.add_argument("--repo", required=True, help="owner/repo on GitHub")
    ap.add_argument("--tag", required=True)
    ap.add_argument("--windows", required=True, type=pathlib.Path)
    ap.add_argument("--macos", type=pathlib.Path, help="zipped Gigvanta.app (ditto -c -k --keepParent)")
    ap.add_argument("--notes", default="")
    ap.add_argument("--page", default="https://gigvanta.eu/", help="website address (default: https://gigvanta.eu/)")
    args = ap.parse_args()

    if not re.fullmatch(r"\d+\.\d+\.\d+", args.version):
        raise SystemExit(f"version must look like 1.2.3, got {args.version!r}")
    if args.repo.count("/") != 1:
        raise SystemExit(f"repo must look like owner/name, got {args.repo!r}")
    base = f"https://github.com/{args.repo}/releases/download/{args.tag}"

    manifest = {
        "version": args.version,
        "published": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "notes": args.notes or f"https://github.com/{args.repo}/releases/tag/{args.tag}",
        "page": args.page or "https://gigvanta.eu/",
        "windows": asset(args.windows, base),
    }
    if args.macos and args.macos.exists():
        manifest["macos"] = asset(args.macos, base)
    print(json.dumps(manifest, indent=2))


if __name__ == "__main__":
    main()
