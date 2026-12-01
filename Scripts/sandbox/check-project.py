#!/usr/bin/env python3
"""Read-only integrity checks for the SingDeck Xcode project.

This does not compile anything. It verifies that the project file and the
files on disk agree, and reports a few structural facts that are easy to
break when adding or moving Swift files.
"""

from __future__ import annotations

import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PROJECT = ROOT / "SingDeck.xcodeproj" / "project.pbxproj"
APP_DIR = ROOT / "SingDeck"
TEST_DIR = ROOT / "SingDeckTests"
APP_ICON = APP_DIR / "Resources" / "Assets.xcassets" / "AppIcon.appiconset"

failures: list[str] = []
warnings: list[str] = []


def fail(message: str) -> None:
    failures.append(message)


def warn(message: str) -> None:
    warnings.append(message)


def read_project() -> str:
    if not PROJECT.is_file():
        fail(f"missing project file: {PROJECT}")
        return ""
    return PROJECT.read_text(encoding="utf-8")


def source_names(project: str, target: str) -> list[str]:
    target_section = re.search(
        rf'/\* {re.escape(target)} \*/ = \{{\s*isa = PBXNativeTarget;(.*?)\n\t\t\}};',
        project,
        re.S,
    )
    if not target_section:
        fail(f"could not find target {target}")
        return []
    phases = re.search(r"buildPhases = \((.*?)\);", target_section.group(1), re.S)
    source_id = re.search(r"([A-F0-9]{24}) /\* Sources \*/", phases.group(1)) if phases else None
    source_phase = re.search(
        rf"{source_id.group(1)} /\* Sources \*/ = \{{.*?files = \((.*?)\);",
        project,
        re.S,
    ) if source_id else None
    if not source_phase:
        fail(f"could not find Sources build phase for {target}")
        return []
    return re.findall(r"/\* ([^ ]+\.swift) in Sources \*/", source_phase.group(1))


def check_swift_sources(project: str) -> None:
    refs = set(
        re.findall(
            r'PBXFileReference;[^\n]*?path = "?([^";]+\.swift)"?;',
            project,
        )
    )
    app_disk = {p.name for p in APP_DIR.rglob("*.swift")}
    test_disk = {p.name for p in TEST_DIR.rglob("*.swift")}
    disk = app_disk | test_disk

    missing_from_project = sorted(disk - refs)
    missing_on_disk = sorted(refs - disk)
    if missing_from_project:
        fail(
            "Swift files on disk but not referenced by the project: "
            + ", ".join(missing_from_project)
        )
    if missing_on_disk:
        fail(
            "Swift files referenced by the project but missing on disk: "
            + ", ".join(missing_on_disk)
        )

    app_sources = source_names(project, "SingDeck")
    target_sources = [("SingDeck", app_sources)]
    if set(app_sources) != app_disk:
        fail("SingDeck Sources build phase does not match app files on disk")
    if test_disk:
        test_sources = source_names(project, "SingDeckTests")
        target_sources.append(("SingDeckTests", test_sources))
        # 无宿主测试与 App 共用这些生产源，不复制实现，也不编入组合根或 UI。
        shared_disk = {
            path.name
            for directory in ("Core", "Infrastructure", "Services")
            for path in (APP_DIR / directory).rglob("*.swift")
        }
        dashboard_models = APP_DIR / "Features" / "Dashboard" / "ViewModels"
        shared_disk |= {
            path.name for path in dashboard_models.glob("*.swift")
            if path.name != "DashboardViewModel.swift"
        }
        if set(test_sources) != shared_disk | test_disk:
            fail("SingDeckTests Sources does not match shared production and test files")

    for target, sources in target_sources:
        if len(sources) != len(set(sources)):
            duplicates = sorted({name for name in sources if sources.count(name) > 1})
            fail(f"duplicate {target} Sources entries: " + ", ".join(duplicates))
        print(f"{target} Sources: {len(set(sources))}")
    print(f"Swift files: {len(app_disk)} app, {len(test_disk)} tests, {len(refs)} referenced")


def check_resources(project: str) -> None:
    resources = re.search(
        r"/\* Resources \*/ = \{.*?files = \((.*?)\);", project, re.S
    )
    if not resources:
        fail("could not find the Resources build phase")
        return
    entries = re.findall(r"/\* ([^*]+?) in Resources \*/", resources.group(1))
    print("Resources: " + (", ".join(entries) if entries else "(none)"))
    if "Assets.xcassets" not in entries:
        warn("Assets.xcassets is not in the Resources build phase")


def check_targets(project: str) -> None:
    # A target name appears both in its PBXNativeTarget section and in the
    # PBXProject's target reference list, so de-duplicate before checking.
    targets = sorted(set(re.findall(r'PBXNativeTarget "([^"]+)"', project)))
    native_target_sections = len(re.findall(r"isa = PBXNativeTarget;", project))
    print(f"Native target sections: {native_target_sections}")
    print("Native targets: " + ", ".join(targets))
    expected = ["SingDeck", "SingDeckTests"] if any(TEST_DIR.rglob("*.swift")) else ["SingDeck"]
    if native_target_sections != len(expected):
        fail(
            f"expected {len(expected)} PBXNativeTarget sections, "
            f"found {native_target_sections}"
        )
    if targets != expected:
        fail(f"expected targets {expected}, found {targets}")


def check_settings(project: str) -> None:
    checks = {
        "MACOSX_DEPLOYMENT_TARGET = 13.0;": "deployment target 13.0",
        "SWIFT_VERSION = 5.0;": "Swift 5.0 language mode",
        "PRODUCT_BUNDLE_IDENTIFIER = com.zhongmingchun.SingDeck;": "bundle identifier",
        "GENERATE_INFOPLIST_FILE = YES;": "generated Info.plist",
    }
    for needle, label in checks.items():
        if needle not in project:
            fail(f"missing build setting: {label}")
    if "DEVELOPMENT_TEAM" not in project:
        warn("no DEVELOPMENT_TEAM is configured (expected for local Debug builds)")
    if "ENABLE_HARDENED_RUNTIME" not in project:
        warn("Hardened Runtime is not enabled")
    if "CODE_SIGN_ENTITLEMENTS" not in project:
        warn("no entitlements file is configured")


def check_imports() -> None:
    allowed = {
        "AppKit",
        "Combine",
        "CoreGraphics",
        "CryptoKit",
        "Darwin",
        "Glibc",  # Linux-only POSIX branch in the shared log reader
        "Foundation",
        "FoundationNetworking",  # Linux-only shim, not expected in the repo
        "JavaScriptCore",
        "SwiftUI",
        "UniformTypeIdentifiers",
        "XCTest",
    }
    found: dict[str, list[str]] = {}
    for path in sorted(APP_DIR.rglob("*.swift")):
        for line in path.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line.startswith("import "):
                continue
            module = line.split()[1].split(".")[0]
            found.setdefault(module, []).append(str(path.relative_to(ROOT)))

    unexpected = {m: files for m, files in found.items() if m not in allowed}
    for module, files in sorted(unexpected.items()):
        fail(f"unexpected import '{module}' in: " + ", ".join(files))
    print("Imports: " + ", ".join(sorted(found)))


def check_app_icon() -> None:
    contents = APP_ICON / "Contents.json"
    if not contents.is_file():
        fail("AppIcon Contents.json is missing")
        return
    images = sorted(APP_ICON.glob("*.png"))
    print(f"AppIcon PNG files: {len(images)}")
    if not images:
        warn("AppIcon has no PNG files; the slot list is empty")


def check_swift_hygiene() -> None:
    for path in sorted(APP_DIR.rglob("*.swift")):
        text = path.read_text(encoding="utf-8")
        rel = path.relative_to(ROOT)
        for marker in ("TODO", "FIXME", "HACK", "try!"):
            if marker in text:
                warn(f"{rel}: contains {marker}")
        if re.search(r"\bprint\(", text):
            warn(f"{rel}: contains print()")


def check_scheme() -> None:
    scheme = ROOT / "SingDeck.xcodeproj" / "xcshareddata" / "xcschemes" / "SingDeck.xcscheme"
    print(f"Shared scheme: {'present' if scheme.is_file() else 'MISSING'}")
    if not scheme.is_file():
        fail("shared scheme SingDeck.xcscheme is missing")


def main() -> int:
    print(f"Repository: {ROOT}")
    project = read_project()
    if project:
        check_swift_sources(project)
        check_resources(project)
        check_targets(project)
        check_settings(project)
    check_imports()
    check_app_icon()
    check_swift_hygiene()
    check_scheme()

    print()
    for message in warnings:
        print(f"WARN  {message}")
    for message in failures:
        print(f"FAIL  {message}")

    if failures:
        print(f"\nProject check failed: {len(failures)} failure(s)")
        return 1
    print(f"\nProject check passed with {len(warnings)} warning(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
