#!/usr/bin/env python3
"""Read-only committed-source inventory for CD-MODERN-001/004/005/108.

No build, dependency resolution, network, runtime data, or writes. Counts
lexical imports in tracked Swift files, including conditional branches.
Target products/resources are declared project entries, not linker evidence.
Run from any directory: python3 Scripts/cd_modern_source_inventory.py
"""
import argparse
import collections
import json
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROJECT = "CrazyDashboard.xcodeproj/project.pbxproj"
COMPAT = "Packages/PToolsCompatibility/Package.swift"
EXPORTS = "Packages/PToolsCompatibility/Sources/PooTools/Exports.swift"
FREEZE = "docs/planning/CD_MODERN_FREEZE_BASELINE.json"
LOCKS = (
    "CrazyDashboard.xcworkspace/xcshareddata/swiftpm/Package.resolved",
    "CrazyDashboard.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
)
# This is deliberately a lexical scan, not a Swift parser/type checker.
IMPORT = re.compile(
    r"^\s*(?:(?:@\w+|public|package|internal|fileprivate|private)\s+)*"
    r"import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?"
    r"([A-Za-z_]\w*)\b"
)
PRODUCT = re.compile(r'\.product\(\s*name:\s*"([^"]+)",\s*package:\s*"([^"]+)"')
PIN = re.compile(r'\.package\(\s*url:\s*"https://github\.com/crazypoo/PTools\.git",\s*revision:\s*"([0-9a-f]{40})"')
# The product's spelling is not always the Swift module name.
MODULE_ALIASES = {"PooToolsNetwork": "PooToolsNetWork"}


def git(*args):
    return subprocess.check_output(["git", "-C", str(ROOT), *args])


def source_at(ref, path):
    return git("show", f"{ref}:{path}").decode("utf-8")


def imports(source):
    """Return unique lexical modules; ignore common multiline comments."""
    result = set()
    depth = 0
    for line in source.splitlines():
        # Remove comment fragments, allowing nested Swift block comments.
        clean = []
        i = 0
        while i < len(line):
            if line.startswith("/*", i):
                depth += 1
                i += 2
            elif depth and line.startswith("*/", i):
                depth -= 1
                i += 2
            elif depth:
                i += 1
            elif line.startswith("//", i):
                break
            else:
                clean.append(line[i])
                i += 1
        match = IMPORT.match("".join(clean))
        if match:
            result.add(match.group(1))
    return sorted(result)


def area(path):
    if path.startswith(("PTSpeedTests/", "PTSpeedUITests/")):
        return path.split("/", 1)[0]
    if path.startswith(("xp400Widget/", "xp400watch Watch App/")):
        return path.split("/", 1)[0]
    if path.startswith("Packages/"):
        return "Packages"
    if path.startswith("Global/"):
        return "/".join(path.split("/")[:2]) if path.count("/") >= 2 else "Global"
    return path.split("/", 1)[0] if "/" in path else "root"


def section(text, name):
    marker = f"/* Begin {name} section */"
    end = f"/* End {name} section */"
    if marker not in text or end not in text:
        return ""
    return text.split(marker, 1)[1].split(end, 1)[0]


def entries(text, section_name):
    # Xcode's committed OpenStep formatting has one object per indent-2
    # header. Report declarations only; don't infer implicit membership.
    block = section(text, section_name)
    pattern = r"^\t\t([A-Fa-f0-9]+)(?: /\* (.*?) \*/)? = \{\n(.*?)^\t\t\};"
    return list(re.finditer(pattern, block, re.M | re.S))


def target_declarations(project):
    result = []
    products = {}
    for m in entries(project, "XCSwiftPackageProductDependency"):
        name = re.search(r"^\s*productName = (.*?);", m.group(3), re.M)
        if name:
            products[m.group(1)] = name.group(1).strip('"')
    resources = {m.group(1): m.group(3) for m in entries(project, "PBXResourcesBuildPhase")}
    for m in entries(project, "PBXNativeTarget"):
        body = m.group(3)
        name = re.search(r"^\s*name = (.*?);", body, re.M)
        package_list = re.search(r"packageProductDependencies = \((.*?)\);", body, re.S)
        ids = re.findall(r"^\s*([A-Fa-f0-9]+)\s*/\*", package_list.group(1), re.M) if package_list else []
        phases = re.search(r"buildPhases = \((.*?)\);", body, re.S)
        phase_ids = re.findall(r"^\s*([A-Fa-f0-9]+)\s*/\*", phases.group(1), re.M) if phases else []
        resource_refs = []
        for phase in phase_ids:
            if phase in resources:
                resource_refs += re.findall(r"/\* (.*?) in Resources \*/", resources[phase])
        synchronized = re.search(r"fileSystemSynchronizedGroups = \((.*?)\);", body, re.S)
        result.append({
            "target": name.group(1).strip('"') if name else m.group(2),
            "direct_package_products": sorted(products.get(i, "UNRESOLVED:" + i) for i in ids),
            "declared_resource_entries": sorted(resource_refs),
            "synchronized_group_labels": re.findall(r"/\* (.*?) \*/", synchronized.group(1)) if synchronized else [],
        })
    return result


def inventory(ref):
    commit = git("rev-parse", "--verify", ref + "^{commit}").decode().strip()
    paths = [p.decode("utf-8") for p in git("ls-tree", "-r", "--name-only", "-z", commit).split(b"\0") if p]
    manifest = json.loads(source_at(commit, FREEZE))
    protected = {x["path"] for x in manifest["protected"]}
    compat = source_at(commit, COMPAT)
    exports = set(imports(source_at(commit, EXPORTS)))
    compat_products = sorted(name for name, package in PRODUCT.findall(compat) if package == "PTools")
    expected_modules = {MODULE_ALIASES.get(name, name) for name in compat_products}
    counts = collections.defaultdict(collections.Counter)
    frozen_umbrella, ordinary_umbrella, ordinary_explicit = [], [], []
    source_counts = collections.Counter()
    for path in paths:
        if not path.endswith(".swift"):
            continue
        scope = "frozen" if path in protected or path.startswith(("Global/BLE/", "Global/OBD/")) else "ordinary"
        modules = imports(source_at(commit, path))
        source_counts[scope] += 1
        counts[scope + ":" + area(path)].update(modules)
        if "PooTools" in modules:
            (frozen_umbrella if scope == "frozen" else ordinary_umbrella).append(path)
        if scope == "ordinary" and "PooTools" not in modules and (
            exports.intersection(modules) or any(m.startswith("PTools") for m in modules)
        ):
            ordinary_explicit.append(path)
    lock_data = {}
    for path in LOCKS:
        lock = json.loads(source_at(commit, path))
        lock_data[path] = {
            "blob": git("rev-parse", commit + ":" + path).decode().strip(),
            "pins": sorted(
                [{"identity": p["identity"], "version": p["state"].get("version"),
                  "revision": p["state"].get("revision")} for p in lock["pins"]],
                key=lambda p: p["identity"],
            ),
        }
    project = source_at(commit, PROJECT)
    pin = PIN.search(compat)
    return {
        "commit": commit,
        "scope": "tracked Swift lexical imports, conditional branches included; directory areas are not target membership",
        "source_counts": dict(source_counts),
        "module_file_counts_by_area": {k: dict(sorted(v.items())) for k, v in sorted(counts.items())},
        "frozen_umbrella_paths": sorted(frozen_umbrella),
        "ordinary_umbrella_paths": sorted(ordinary_umbrella),
        "ordinary_explicit_ptools_paths": sorted(ordinary_explicit),
        "compatibility": {
            "ptools_revision": pin.group(1) if pin else None,
            "declared_ptools_products": compat_products,
            "exported_modules": sorted(exports),
            "missing_matching_exports": sorted(expected_modules - exports),
            "unmatched_exports": sorted(exports - expected_modules),
        },
        "targets": target_declarations(project),
        "locks": lock_data,
        "podfile_lock_blob": git("rev-parse", commit + ":Podfile.lock").decode().strip(),
        "unverified": [
            "actual Xcode target membership and compiler symbol ownership",
            "conditional compilation paths, linker duplicate symbols, package resolution",
            "Bundle.module and copied runtime resources, third-party license terms",
            "compiler warnings, runtime and vehicle acceptance",
        ],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ref", default="HEAD", help="committed Git ref; no working-tree files")
    args = parser.parse_args()
    print(json.dumps(inventory(args.ref), indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
