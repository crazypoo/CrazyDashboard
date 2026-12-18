#!/usr/bin/env python3
"""Scan tracked source files for credentials and signing material without printing values."""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ERRORS: list[str] = []
PRIVATE_KEY_HEADER = re.compile(
    r"-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----",
    re.IGNORECASE,
)
SENSITIVE_ASSIGNMENT = re.compile(
    r"^\s*(?:QWEATHER_PRIVATE_KEY|ASC_PRIVATE_KEY|APP_STORE_CONNECT_PRIVATE_KEY)\s*=\s*(.*?)\s*$",
    re.IGNORECASE,
)
PROTECTED_SUFFIXES = {".p8", ".p12", ".mobileprovision", ".pem", ".key"}


def require(condition: bool, message: str) -> None:
    if not condition:
        ERRORS.append(message)


def tracked_paths() -> list[Path]:
    result = subprocess.run(
        ["git", "ls-files", "-z"],
        cwd=ROOT,
        check=True,
        stdout=subprocess.PIPE,
    )
    return [
        ROOT / item.decode("utf-8", errors="replace")
        for item in result.stdout.split(b"\0")
        if item
    ]


paths = tracked_paths()
for path in paths:
    relative = path.relative_to(ROOT).as_posix()
    if path.suffix.lower() in PROTECTED_SUFFIXES:
        require(False, f"Signing material must not be tracked: {relative}")
        continue
    if relative.endswith("/Secrets.xcconfig") or relative == "Secrets.xcconfig":
        require(False, f"Local secrets file must not be tracked: {relative}")
        continue
    if not path.is_file() or path.stat().st_size > 4 * 1024 * 1024:
        continue
    try:
        text = path.read_text(encoding="utf-8")
    except (UnicodeDecodeError, OSError):
        continue

    if PRIVATE_KEY_HEADER.search(text):
        require(False, f"Private-key block found in tracked source: {relative}")

    for line in text.splitlines():
        match = SENSITIVE_ASSIGNMENT.match(line)
        if not match:
            continue
        value = match.group(1).strip().strip('"').strip("'")
        if value and not value.startswith("$("):
            require(False, f"Credential assignment found in tracked source: {relative}")

    if relative.endswith("PTSpeed/Info.plist"):
        for key in ("QWeatherPrivateKey", "QWeatherProjectID", "QWeatherKeyID", "QWeatherHost"):
            require(
                f"<key>{key}</key>" not in text,
                f"Provider credential field appears in app Info.plist: {key}",
            )

gitignore = (ROOT / ".gitignore").read_text(encoding="utf-8")
for pattern in ("PTSpeed/Config/Secrets.xcconfig", "*.p8", "*.p12", "*.mobileprovision"):
    require(pattern in gitignore, f".gitignore is missing {pattern}")

if ERRORS:
    print("Secret hygiene scan failed:")
    for error in ERRORS:
        print(f"- {error}")
    sys.exit(1)

print("No tracked private-key material or credential assignments were found.")
