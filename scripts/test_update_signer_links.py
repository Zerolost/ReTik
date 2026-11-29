#!/usr/bin/env python3
"""Verify release IPA links, signer URLs, UI parity, and fallbacks."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SWIFT = ROOT / "ReTik/UpdateLinks.swift"
ABOUT = (ROOT / "ReTik/DYSettingsScreen.swift").read_text()
NOTES = (ROOT / "ReTik/DDReleaseNotes.swift").read_text()
CHECKER = (ROOT / "ReTik/UpdateChecker.swift").read_text()
README = (ROOT / "README.md").read_text()

PROJECT = ROOT / "ReTik.xcodeproj/project.pbxproj"
PROJECT_YML = (ROOT / "project.yml").read_text()
WORKFLOW = (ROOT / ".github/workflows/ipa.yml").read_text()


def parse_openstep(path):
    """Parse the PBX plist subset needed for object/reference validation."""
    import json
    import re

    text = path.read_text()
    token_re = re.compile(r'\s+|/\*.*?\*/|//[^\n]*|"(?:\\.|[^"\\])*"|[{}()=;,]|[^\s{}()=;,]+', re.S)
    tokens = [m.group() for m in token_re.finditer(text)
              if not m.group().isspace() and not m.group().startswith(("/*", "//"))]
    pos = 0

    def take(expected=None):
        nonlocal pos
        token = tokens[pos]
        pos += 1
        if expected is not None and token != expected:
            raise AssertionError(f"expected {expected!r}, got {token!r}")
        return token

    def atom(token):
        return json.loads(token) if token.startswith('"') else token

    def value():
        token = take()
        if token == "{":
            result = {}
            while tokens[pos] != "}":
                key = atom(take())
                take("=")
                result[key] = value()
                take(";")
            take("}")
            return result
        if token == "(":
            result = []
            while tokens[pos] != ")":
                result.append(value())
                if tokens[pos] == ",":
                    take(",")
                elif tokens[pos] != ")":
                    raise AssertionError(f"expected comma, got {tokens[pos]!r}")
            take(")")
            return result
        return atom(token)

    parsed = value()
    assert pos == len(tokens), "unexpected trailing PBX project tokens"
    return parsed


def validate_project_references():
    import re

    project = parse_openstep(PROJECT)
    objects = project["objects"]
    identifiers = set(objects)
    refs = set()

    def collect(value):
        if isinstance(value, dict):
            for key, child in value.items():
                collect(key)
                collect(child)
        elif isinstance(value, list):
            for child in value:
                collect(child)
        elif isinstance(value, str) and re.fullmatch(r"[A-F0-9]{24}", value):
            refs.add(value)

    collect(project)
    assert refs <= identifiers, f"dangling PBX object IDs: {sorted(refs - identifiers)}"

    file_refs = [oid for oid, obj in objects.items()
                 if obj.get("isa") == "PBXFileReference" and obj.get("path") == "UpdateLinks.swift"]
    assert len(file_refs) == 1, f"expected one UpdateLinks.swift PBXFileReference, got {len(file_refs)}"
    file_ref = file_refs[0]
    build_files = [oid for oid, obj in objects.items()
                   if obj.get("isa") == "PBXBuildFile" and obj.get("fileRef") == file_ref]
    assert len(build_files) == 1, f"expected one UpdateLinks.swift PBXBuildFile, got {len(build_files)}"
    build_file = build_files[0]

    groups = [obj for obj in objects.values() if obj.get("isa") == "PBXGroup"
              and obj.get("path") == "ReTik" and file_ref in obj.get("children", [])]
    assert len(groups) == 1, "UpdateLinks.swift must be a child of the ReTik PBXGroup"
    source_group = groups[0]
    app_targets = [obj for obj in objects.values() if obj.get("isa") == "PBXNativeTarget"
                   and obj.get("name") == "ReTik" and obj.get("productType") == "com.apple.product-type.application"]
    assert len(app_targets) == 1, "expected exactly one ReTik application target"
    app_source_phases = [objects[phase] for phase in app_targets[0].get("buildPhases", [])
                         if objects[phase].get("isa") == "PBXSourcesBuildPhase"]
    app_build_files = {build_file_id for phase in app_source_phases for build_file_id in phase.get("files", [])}
    app_file_refs = {objects[build_file_id].get("fileRef") for build_file_id in app_build_files}
    swift_refs = {child for child in source_group.get("children", [])
                  if objects[child].get("isa") == "PBXFileReference"
                  and objects[child].get("lastKnownFileType") == "sourcecode.swift"}
    missing_swift_refs = swift_refs - app_file_refs
    assert not missing_swift_refs, f"ReTik Swift files missing from target Sources phase: {sorted(missing_swift_refs)}"
    disk_swift_files = {path.name for path in (ROOT / "ReTik").glob("*.swift")}
    project_swift_files = {objects[ref].get("path") for ref in swift_refs}
    assert disk_swift_files == project_swift_files, \
        f"PBX group/source mismatch: missing={sorted(disk_swift_files - project_swift_files)}, stale={sorted(project_swift_files - disk_swift_files)}"
    sources = [oid for oid, obj in objects.items() if obj.get("isa") == "PBXSourcesBuildPhase"
               and build_file in obj.get("files", [])]
    assert len(sources) == 1, "UpdateLinks.swift must occur in exactly one PBXSourcesBuildPhase"
    targets = [obj for obj in objects.values() if obj.get("isa") == "PBXNativeTarget"
               and obj.get("name") == "ReTik" and obj.get("productType") == "com.apple.product-type.application"]
    assert len(targets) == 1 and sources[0] in targets[0].get("buildPhases", []), \
        "UpdateLinks.swift sources phase must belong to the ReTik app target"


HARNESS = r'''import Foundation

let repo = "Zerolost/ReTik"
let versionIPA = DDUpdateLink.ipaURL(for: "1.7.6", repo: repo)
precondition(versionIPA.absoluteString == "https://github.com/Zerolost/ReTik/releases/download/v1.7.6/ReTik.ipa")
precondition(DDUpdateLink.latestIPAURL(repo: repo).absoluteString == "https://github.com/Zerolost/ReTik/releases/latest/download/ReTik.ipa")

let nested = URL(string: "https://example.com/ReTik.ipa?token=a%26b&next=https%3A%2F%2Fhost.test%2Fx")!
let lc = DDUpdateLink.url(for: .lcSign, ipaURL: nested)
let lcParts = URLComponents(url: lc, resolvingAgainstBaseURL: false)!
precondition(lc.scheme == "loadcontroller" && lc.host == "import")
precondition(lcParts.queryItems?.first(where: { $0.name == "url" })?.value == nested.absoluteString)
precondition(lcParts.queryItems?.first(where: { $0.name == "name" })?.value == "ReTik.ipa")
precondition(lc.absoluteString.contains("%26"))
precondition(!lc.absoluteString.contains("&next="))

let en = DDUpdateLink.url(for: .enSign, ipaURL: versionIPA)
precondition(en.absoluteString == "enq-app://install/https://github.com/Zerolost/ReTik/releases/download/v1.7.6/ReTik.ipa")
precondition(URLComponents(url: en, resolvingAgainstBaseURL: false)?.host == "install")
print("ok update signer URL construction")
'''

with tempfile.TemporaryDirectory(prefix="retik-update-links-") as tmp:
    main = Path(tmp) / "main.swift"
    binary = Path(tmp) / "test-links"
    main.write_text(HARNESS)
    subprocess.run(["swiftc", str(SWIFT), str(main), "-o", str(binary)], check=True)
    result = subprocess.run([str(binary)], check=True, capture_output=True, text=True)
    assert "ok update signer URL construction" in result.stdout

assert 'DDUpdateActions(ipaURL: DDUpdateChecker.latestIPAURL' in ABOUT
assert 'DDUpdateActions(ipaURL: DDUpdateChecker.ipaURL(for: version)' in NOTES
for label in ("在 LCSign 中导入", "在易能签中导入", "下载 IPA"):
    assert label in ABOUT
assert 'if !opened { UIApplication.shared.open(ipaURL) }' in CHECKER
assert 'static func download(_ ipaURL: URL)' in CHECKER
assert "https://github.com/cc158999/EnSign/blob/main/docs/url-scheme.md" in README
assert "enq-app://install/" in README
assert "loadcontroller://import" in README
assert "xcode-27" in README and "fetch-vlckit.sh" in README
assert "ReTik.xcodeproj" in README and "XcodeGen" in README
assert "该回调只反映系统是否处理了打开请求" in README
assert "LSApplicationQueriesSchemes" in README
assert "全能签" in README and "轻松签" in README
assert "canOpenURL" not in CHECKER
assert "path: ReTik" in PROJECT_YML
assert 'runs-on: xcode-27' in WORKFLOW and "./scripts/fetch-vlckit.sh" in WORKFLOW
assert "-project ReTik.xcodeproj" in WORKFLOW
validate_project_references()
print("ok update entry parity and direct-download fallback")
