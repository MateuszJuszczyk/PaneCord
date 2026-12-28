#!/usr/bin/env python3
"""List the resolved macOS dependency graph and include the notices in local sources."""
from pathlib import Path
import json
import subprocess

core = Path(__file__).resolve().parents[1] / "core"
targets = ("aarch64-apple-darwin", "x86_64-apple-darwin")


def cargo(*args):
    return subprocess.check_output(["cargo", *args, "--locked", "--offline"], cwd=core, text=True)


packages_by_key = {}
workspace_members = set()
for target in targets:
    tree = cargo("tree", "-p", "pc-ffi", "--target", target, "-e", "normal", "--prefix", "none")
    dependencies = {(name, version[1:]) for name, version, *_ in map(str.split, tree.splitlines())}
    metadata = json.loads(cargo("metadata", "--filter-platform", target, "--format-version", "1"))
    packages = [pkg for pkg in metadata["packages"] if (pkg["name"], pkg["version"]) in dependencies]
    if {(pkg["name"], pkg["version"]) for pkg in packages} != dependencies:
        raise SystemExit("Incomplete Cargo metadata for the app dependency graph")
    workspace_members.update(metadata["workspace_members"])
    for pkg in packages:
        packages_by_key[(pkg["name"], pkg["version"])] = pkg
packages = list(packages_by_key.values())

notices = Path(__file__).resolve().parent / "notices"


def supplemental_notice(package):
    """Some published crates omit files kept at the workspace root."""
    name = package["name"]
    license_id = package["license"]
    if license_id == "MPL-2.0":
        return notices / "MPL-2.0.txt"
    if license_id in ("Apache-2.0", "MIT/Apache-2.0", "MIT OR Apache-2.0",
                      "Unlicense OR MIT OR Apache-2.0"):
        # Share the full Apache text already shipped by the locked serde crate.
        serde = next(item for item in packages if item["name"] == "serde")
        return Path(serde["manifest_path"]).parent / "LICENSE-APACHE"
    if name == "davey" and package["version"] == "0.1.5":
        return core.parent / "THIRD_PARTY_VOICE_NOTICES.txt"
    if license_id == "MIT" and (name == "openmls" or name.startswith("openmls_")):
        return notices / "openmls.txt"
    if name in {"alloc-stdlib", "stream_lib", "convert_case", "serenity-voice-model"}:
        return notices / f"{name}.txt"
    raise SystemExit(f"Review the missing license text for {name} {package['version']}")


reviewed = set((notices / "reviewed-licenses.txt").read_text().splitlines())
texts = {}
print("PaneCord for macOS. Rust packages resolved for pc-ffi, including procedural macros.")
print("License expressions come from Cargo metadata. Numbers refer to texts below.")
print("Supplemental texts come from the upstream projects and the accompanying notices.\n")
for package in sorted(packages, key=lambda p: (p["name"], p["version"])):
    if package["id"] in workspace_members:
        continue
    name, version = package["name"], package["version"]
    if package["license"] not in reviewed:
        raise SystemExit(f"Review license for {name} {version}: {package['license']}")
    root = Path(package["manifest_path"]).parent
    files = [p for p in root.iterdir() if p.name.lower().startswith(
        ("license", "licence", "notice", "copying", "copyright")) and p.is_file()]
    if not any(path.name.lower().startswith(("license", "licence", "copying")) for path in files):
        supplemental = supplemental_notice(package)
    else:
        supplemental = None
    if name == "libopus_sys":
        files.append(root / "opus/COPYING")
    if name == "btls-sys":
        files.append(root / "deps/boringssl/LICENSE")
    for path in files:
        if not path.resolve().is_relative_to(root.resolve()):
            raise SystemExit("License path outside package")
    if supplemental:
        files.append(supplemental)
    refs = []
    for path in sorted(files):
        text = path.read_text(encoding="utf-8").strip()
        if not text:
            raise SystemExit(f"Empty license file for {name} {version}: {path.name}")
        refs.append(str(texts.setdefault(text, len(texts) + 1)))
    url = package["repository"] or f"https://crates.io/crates/{name}/{version}"
    if not refs:
        raise SystemExit(f"Empty license files for {name} {version}")
    print(f"{name} {version} | {package['license'] or 'see source'} | {url} | {', '.join(refs)}")
for text, number in texts.items():
    print(f"\n--- {number} ---\n{text}")
