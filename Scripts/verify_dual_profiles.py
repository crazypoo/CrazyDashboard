#!/usr/bin/env python3
"""Static configuration guard for CrazyDashboard local build profiles."""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "CrazyDashboard.xcodeproj/project.pbxproj"
PODFILE = ROOT / "Podfile"
PROFILES = {
    "Debug-Unsigned": "CD_LOCAL_ONLY",
    "Debug-Free": "CD_FREE_DEVELOPMENT",
}
ERRORS: list[str] = []


def require(condition: bool, message: str) -> None:
    if not condition:
        ERRORS.append(message)


def config_objects(project_text: str, name: str) -> list[str]:
    section_start = project_text.index("/* Begin XCBuildConfiguration section */")
    section_end = project_text.index("/* End XCBuildConfiguration section */", section_start)
    section = project_text[section_start:section_end]
    starts = list(re.finditer(
        rf"^\s*[A-F0-9]{{24}} /\* {re.escape(name)} \*/ = \{{",
        section,
        re.MULTILINE,
    ))
    objects: list[str] = []
    for match in starts:
        next_object = re.search(
            r"^\s*[A-F0-9]{24} /\* .*? \*/ = \{",
            section[match.end():],
            re.MULTILINE,
        )
        end = match.end() + next_object.start() if next_object else len(section)
        objects.append(section[match.start():end])
    return objects


def setting_value(block: str, key: str) -> str | None:
    match = re.search(rf"^\s*{re.escape(key)}\s*=\s*([^;]*);", block, re.MULTILINE)
    return match.group(1).strip() if match else None


if not PROJECT.exists():
    print(f"Missing project file: {PROJECT}", file=sys.stderr)
    sys.exit(2)

project_text = PROJECT.read_text(encoding="utf-8")
for profile, compile_flag in PROFILES.items():
    objects = config_objects(project_text, profile)
    require(len(objects) == 6, f"{profile}: expected 6 project/target configurations, found {len(objects)}")
    for index, block in enumerate(objects, start=1):
        expected = f'"DEBUG {compile_flag}"'
        require(
            setting_value(block, "SWIFT_ACTIVE_COMPILATION_CONDITIONS") == expected,
            f"{profile} object {index}: profile compiler condition is missing or mixed",
        )
        for key in (
            "CODE_SIGNING_ALLOWED",
            "CODE_SIGNING_REQUIRED",
            "CODE_SIGN_INJECT_BASE_ENTITLEMENTS",
            "REGISTER_APP_GROUPS",
        ):
            require(setting_value(block, key) == "NO", f"{profile} object {index}: {key} must be NO")
        for key in (
            "CODE_SIGN_IDENTITY",
            "CODE_SIGN_ENTITLEMENTS",
            "DEVELOPMENT_TEAM",
            "PROVISIONING_PROFILE",
            "PROVISIONING_PROFILE_SPECIFIER",
        ):
            require(setting_value(block, key) == '""', f"{profile} object {index}: {key} must be empty")

    xcconfig = ROOT / "PTSpeed/Config" / f"{profile}.xcconfig"
    require(xcconfig.exists(), f"Missing {xcconfig.relative_to(ROOT)}")
    if xcconfig.exists():
        config_text = xcconfig.read_text(encoding="utf-8")
        require(compile_flag in config_text, f"{profile}: missing {compile_flag}")
        require("Secrets.xcconfig" not in config_text, f"{profile}: must not load local secrets")
        require("CODE_SIGNING_ALLOWED = NO" in config_text, f"{profile}: signing must be disabled")
        require("CODE_SIGN_ENTITLEMENTS =" in config_text, f"{profile}: entitlement injection must be empty")
        require("DEVELOPMENT_TEAM =" in config_text, f"{profile}: Team ID must be empty")
        for key in ("QWeatherPrivateKey", "QWeatherProjectID", "QWeatherKeyID", "QWeatherHost"):
            require(f"INFOPLIST_KEY_{key}" not in config_text, f"{profile}: {key} must not be injected")

    scheme_path = ROOT / "CrazyDashboard.xcodeproj/xcshareddata/xcschemes" / f"PTSpeed-{'Unsigned' if profile == 'Debug-Unsigned' else 'Free'}.xcscheme"
    require(scheme_path.exists(), f"Missing {scheme_path.relative_to(ROOT)}")
    if scheme_path.exists():
        scheme_text = scheme_path.read_text(encoding="utf-8")
        require(f'buildConfiguration="{profile}"' in scheme_text, f"{profile}: scheme does not select its profile")
        require("<ArchiveAction" not in scheme_text, f"{profile}: local scheme must not expose Archive")

podfile_text = PODFILE.read_text(encoding="utf-8") if PODFILE.exists() else ""

for configuration, compile_flag in (
    ("Debug", "CD_FULL_DEVELOPMENT"),
    ("Release", "CD_RELEASE"),
):
    xcconfig = ROOT / "PTSpeed/Config" / f"{configuration}.xcconfig"
    require(xcconfig.exists(), f"Missing {xcconfig.relative_to(ROOT)}")
    if xcconfig.exists():
        config_text = xcconfig.read_text(encoding="utf-8")
        require(compile_flag in config_text, f"{configuration}: missing {compile_flag}")
        require(
            "INFOPLIST_KEY_QWeatherPrivateKey" not in config_text,
            f"{configuration}: provider signing key must not enter the app bundle",
        )

team_values = re.findall(r"^\s*DEVELOPMENT_TEAM\s*=\s*([^;]*);", project_text, re.MULTILINE)
require(
    all(value.strip() in ('""', "$(DEVELOPMENT_TEAM)") for value in team_values),
    "Project must not hard-code a Team ID",
)
require("'Debug-Unsigned' => :debug" in podfile_text, "Podfile does not map Debug-Unsigned")
require("'Debug-Free' => :debug" in podfile_text, "Podfile does not map Debug-Free")

build_script = ROOT / "Scripts/build_local_unsigned.sh"
require(build_script.exists(), "Missing local unsigned build entrypoint")
if build_script.exists():
    script_text = build_script.read_text(encoding="utf-8")
    require("-allowProvisioningUpdates" not in script_text, "Local build must not request provisioning updates")
    require('scheme="PTSpeed-Unsigned"' in script_text, "Unsigned selector is missing")
    require('scheme="PTSpeed-Free"' in script_text, "Free selector is missing")
    require("CODE_SIGNING_ALLOWED=NO" in script_text, "Local build must disable signing")

if ERRORS:
    print("Dual-profile static guard failed:")
    for error in ERRORS:
        print(f"- {error}")
    sys.exit(1)

print("Dual-profile configuration is structurally ready for owner-run build acceptance.")
