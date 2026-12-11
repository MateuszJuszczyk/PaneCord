#!/usr/bin/env python3
"""List the resolved macOS dependency graph and include the notices in local sources."""
from pathlib import Path
import json
import subprocess

core = Path(__file__).resolve().parents[1] / "core"
target = "aarch64-apple-darwin"


def cargo(*args):
    return subprocess.check_output(["cargo", *args, "--locked", "--offline"], cwd=core, text=True)


tree = cargo("tree", "-p", "pc-ffi", "--target", target, "-e", "normal", "--prefix", "none")
dependencies = {(name, version[1:]) for name, version, *_ in map(str.split, tree.splitlines())}
metadata = json.loads(cargo("metadata", "--filter-platform", target, "--format-version", "1"))
packages = [pkg for pkg in metadata["packages"] if (pkg["name"], pkg["version"]) in dependencies]
if {(pkg["name"], pkg["version"]) for pkg in packages} != dependencies:
    raise SystemExit("Incomplete Cargo metadata for the app dependency graph")

texts = {}
print("PaneCord for macOS. Rust packages resolved for pc-ffi, including procedural macros.")
print("License expressions come from Cargo metadata. Numbers refer to texts below.")
print("Where a crate omits its license text, see the linked source and the accompanying notices.\n")
for package in sorted(packages, key=lambda p: (p["name"], p["version"])):
    if package["id"] in metadata["workspace_members"]:
        continue
    root = Path(package["manifest_path"]).parent
    files = [p for p in root.iterdir() if p.name.lower().startswith(
        ("license", "licence", "notice", "copying", "copyright")) and p.is_file()]
    if package["name"] == "btls-sys":
        files.append(root / "deps/boringssl/LICENSE")
    refs = []
    for path in sorted(files):
        if not path.resolve().is_relative_to(root.resolve()):
            raise SystemExit("License path outside package")
        text = path.read_text(encoding="utf-8").strip()
        if text:
            refs.append(str(texts.setdefault(text, len(texts) + 1)))
    name, version = package["name"], package["version"]
    url = package["repository"] or f"https://crates.io/crates/{name}/{version}"
    print(f"{name} {version} | {package['license'] or 'see source'} | {url} | {', '.join(refs) or 'see source'}")
for text, number in texts.items():
    print(f"\n--- {number} ---\n{text}")
