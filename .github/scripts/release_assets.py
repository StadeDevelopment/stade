import contextlib
import hashlib
import json
import re
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

MACHO_MAGICS = (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca")
THIN_MAGIC = b"\xcf\xfa\xed\xfe"
LC_SEGMENT_64 = 0x19
SIGNATURE_DIRECTORY = "_CodeSignature"
SIGNATURE_SUFFIX = ".sig"
HEX64 = re.compile(r"[0-9a-f]{64}")
CORE_NATIVE_CHECKSUM = "stade-core-native/sha256.txt"
CORE_NATIVE_LIBRARY = "stade-core-native/libstade_core_ffi.dylib"


class Rejected(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise Rejected(reason)


def run(command, **options):
    return subprocess.run([str(part) for part in command], capture_output=True, text=True, **options)


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def is_macho(data):
    return data[:4] in MACHO_MAGICS and not (data[:4] == b"\xca\xfe\xba\xbe" and len(data) > 8 and int.from_bytes(data[4:8], "big") > 30)


def slices(data):
    if data[:4] == THIN_MAGIC:
        return [0]
    if data[:4] == b"\xca\xfe\xba\xbe":
        count = int.from_bytes(data[4:8], "big")
        return [int.from_bytes(data[8 + 20 * i + 8:8 + 20 * i + 12], "big") for i in range(count)]
    return []


def linkedit_vmsizes(data):
    found = []
    for base in slices(data):
        if data[base:base + 4] != THIN_MAGIC:
            continue
        commands = int.from_bytes(data[base + 16:base + 20], "little")
        cursor = base + 32
        for _ in range(commands):
            command = int.from_bytes(data[cursor:cursor + 4], "little")
            size = int.from_bytes(data[cursor + 4:cursor + 8], "little")
            if command == LC_SEGMENT_64 and data[cursor + 8:cursor + 24].rstrip(b"\0") == b"__LINKEDIT":
                found.append((cursor + 32, int.from_bytes(data[cursor + 32:cursor + 40], "little"),
                              int.from_bytes(data[cursor + 48:cursor + 56], "little")))
            cursor += size
    return found


def normalised_unsigned(data, folder):
    path = Path(tempfile.mkstemp(dir=folder)[1])
    path.write_bytes(data)
    subprocess.run(["/usr/bin/codesign", "--remove-signature", str(path)], capture_output=True)
    stripped = bytearray(path.read_bytes())
    path.unlink()
    sizes = linkedit_vmsizes(stripped)
    for position, _, _ in sizes:
        stripped[position:position + 8] = bytes(8)
    return hashlib.sha256(bytes(stripped)).hexdigest(), [(vmsize, filesize) for _, vmsize, filesize in sizes]


def signature_only(data, data_after, folder):
    before, sizes = normalised_unsigned(data, folder)
    after, sizes_after = normalised_unsigned(data_after, folder)
    return before == after and len(sizes) == len(sizes_after) and all(vmsize >= filesize for vmsize, filesize in sizes_after)


def bundle_files(root):
    rows = {}
    for path in sorted(root.rglob("*")):
        relative = path.relative_to(root).as_posix()
        if path.is_symlink():
            rows[relative] = ("link", str(path.readlink()))
        elif path.is_file():
            rows[relative] = ("file", path)
    return rows


def jar_rows(path):
    with zipfile.ZipFile(path) as archive:
        return [(info.filename, info.compress_type, info.date_time, archive.read(info)) for info in archive.infolist()]


def core_checksum_follows_library(checksum, checksum_after, library, folder):
    if library is None:
        return False
    data, data_after = library
    return (checksum.decode("ascii", "replace").strip() == hashlib.sha256(data).hexdigest()
            and checksum_after.decode("ascii", "replace").strip() == hashlib.sha256(data_after).hexdigest()
            and is_macho(data) and is_macho(data_after) and signature_only(data, data_after, folder))


def compare_jar(before, after, folder, notes):
    left, right = jar_rows(before), jar_rows(after)
    if [r[0] for r in left] != [r[0] for r in right]:
        return ["entry names or order changed"]
    problems = []
    libraries = {name: (data, data_after) for (name, _, _, data), (_, _, _, data_after) in zip(left, right)
                 if name == CORE_NATIVE_LIBRARY}
    for (name, method, stamp, data), (_, method_after, stamp_after, data_after) in zip(left, right):
        if (method, stamp) != (method_after, stamp_after):
            problems.append(f"{name}: compression or timestamp changed")
        if data == data_after:
            continue
        if name == CORE_NATIVE_CHECKSUM and core_checksum_follows_library(data, data_after, libraries.get(CORE_NATIVE_LIBRARY), folder):
            notes.append(f"{before.name}!/{name}")
            continue
        if is_macho(data) and is_macho(data_after) and signature_only(data, data_after, folder):
            notes.append(f"{before.name}!/{name}")
            continue
        problems.append(f"{name}: content changed")
    return problems


def compare_bundles(before_root, after_root):
    before, after = bundle_files(before_root), bundle_files(after_root)
    report = {"signature_only": [], "identical": 0, "problems": []}
    with tempfile.TemporaryDirectory() as folder:
        for relative in sorted(set(before) | set(after)):
            in_signature = SIGNATURE_DIRECTORY in relative.split("/") or relative == "Contents/CodeResources"
            if relative not in after or relative not in before:
                if not in_signature:
                    report["problems"].append(("removed " if relative not in after else "added ") + relative)
                continue
            kind, left = before[relative]
            kind_after, right = after[relative]
            if kind != kind_after or kind == "link":
                if (kind, left) != (kind_after, right):
                    report["problems"].append(f"link or type changed {relative}")
                continue
            if in_signature:
                continue
            data, data_after = left.read_bytes(), right.read_bytes()
            if data == data_after:
                report["identical"] += 1
            elif relative.endswith(".jar"):
                notes = []
                report["problems"] += [f"{relative}: {p}" for p in compare_jar(left, right, folder, notes)]
                report["signature_only"] += notes
            elif is_macho(data) and is_macho(data_after) and signature_only(data, data_after, folder):
                report["signature_only"].append(relative)
            else:
                report["problems"].append(f"content changed {relative}")
    report["status"] = "PASS" if not report["problems"] else "FAIL"
    return report


def signing_facts(path):
    shown = run(["/usr/bin/codesign", "-dv", "--verbose=4", path])
    text = shown.stdout + shown.stderr
    authorities = re.findall(r"^Authority=(.+)$", text, re.M)
    team = re.search(r"^TeamIdentifier=(.+)$", text, re.M)
    flags = re.search(r"flags=0x[0-9a-f]+\(([^)]*)\)", text)
    return {"exit": shown.returncode, "authorities": authorities, "team": team.group(1).strip() if team else None,
            "flags": flags.group(1).split(",") if flags else []}


def verify_developer_id(path, team, hardened_runtime):
    checked = run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "--verbose=2", path])
    require(checked.returncode == 0, "SIGNATURE_INVALID")
    facts = signing_facts(path)
    require(facts["exit"] == 0, "SIGNATURE_INVALID")
    require(facts["authorities"][:1] != [] and facts["authorities"][0].startswith("Developer ID Application:"), "NOT_DEVELOPER_ID")
    require(facts["team"] == team, "WRONG_DEVELOPER_ID")
    if hardened_runtime:
        require("runtime" in facts["flags"], "NO_HARDENED_RUNTIME")
    return facts


def verify_notarized(dmg):
    stapled = run(["/usr/bin/xcrun", "stapler", "validate", dmg])
    require(stapled.returncode == 0, "NOT_STAPLED")
    assessed = run(["/usr/sbin/spctl", "--assess", "--type", "open", "--context", "context:primary-signature", "-vv", dmg])
    require(assessed.returncode == 0 and "Notarized Developer ID" in assessed.stdout + assessed.stderr, "NOT_NOTARIZED")


@contextlib.contextmanager
def mounted(dmg):
    with tempfile.TemporaryDirectory() as folder:
        point = Path(folder) / "mount"
        point.mkdir()
        attached = run(["/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", point, dmg])
        require(attached.returncode == 0, "DMG_UNREADABLE")
        try:
            yield point
        finally:
            run(["/usr/bin/hdiutil", "detach", "-force", point])


def single_app(mount):
    apps = [p for p in mount.iterdir() if p.suffix == ".app" and not p.is_symlink()]
    require(len(apps) == 1, "DMG_LAYOUT")
    return apps[0]


def approved_notarized_dmg(product, version, dmg, approved, team):
    require(HEX64.fullmatch(approved or "") is not None, "APPROVAL_MISSING")
    require(re.fullmatch(r"[A-Z0-9]{10}", team or "") is not None, "TEAM_MISSING")
    require(dmg.name == f"{product}-{version}.dmg", "DMG_NAME")
    actual = sha256(dmg)
    require(actual == approved, "APPROVAL_HASH_MISMATCH")
    verify_developer_id(dmg, team, hardened_runtime=False)
    verify_notarized(dmg)
    return actual


def published_dmg(product, version, dmg, approved, team, report_path):
    dmg = Path(dmg)
    actual = approved_notarized_dmg(product, version, dmg, approved, team)
    with mounted(dmg) as final_mount:
        app = single_app(final_mount)
        facts = verify_developer_id(app, team, hardened_runtime=True)
    report = {"status": "PASS", "product": product, "version": version, "team": team, "approved_sha256": approved,
              "app_authority": facts["authorities"][0], "app_flags": facts["flags"],
              "packages": {".dmg": {"name": dmg.name, "sha256": actual, "size": dmg.stat().st_size}}, "signatures": {}}
    Path(report_path).write_text(json.dumps(report, indent=1, sort_keys=True) + "\n")


def final_dmg(product, version, dmg, approved, team, ci_dmg, report_path):
    dmg, ci_dmg = Path(dmg), Path(ci_dmg)
    actual = approved_notarized_dmg(product, version, dmg, approved, team)
    with mounted(dmg) as final_mount, mounted(ci_dmg) as ci_mount:
        app, ci_app = single_app(final_mount), single_app(ci_mount)
        require(app.name == ci_app.name, "DMG_LAYOUT")
        facts = verify_developer_id(app, team, hardened_runtime=True)
        mapping = compare_bundles(ci_app, app)
    require(mapping["status"] == "PASS", "CONTENT_CHANGED")
    report = {"status": "PASS", "product": product, "version": version, "team": team, "approved_sha256": approved,
              "ci_dmg_sha256": sha256(ci_dmg), "app_authority": facts["authorities"][0], "app_flags": facts["flags"],
              "mapping": {"identical": mapping["identical"], "signature_only": len(mapping["signature_only"])},
              "packages": {".dmg": {"name": dmg.name, "sha256": actual, "size": dmg.stat().st_size}}, "signatures": {}}
    Path(report_path).write_text(json.dumps(report, indent=1, sort_keys=True) + "\n")


def updater_key(source):
    found = re.search(r'const val UPDATE_SIGNING_PUBLIC_KEY = "([0-9a-f]{64})"', Path(source).read_text())
    require(found is not None, "UPDATER_KEY_MISSING")
    return found.group(1)


def record_signature(report_path, signature, public_key, signer):
    signature = Path(signature)
    report = json.loads(Path(report_path).read_text())
    require(report.get("status") == "PASS", "UNVERIFIED")
    require(signature.name.endswith(SIGNATURE_SUFFIX), "SIGNATURE_NAME")
    installer = signature.with_name(signature.name[:-len(SIGNATURE_SUFFIX)])
    verified = {entry["name"]: entry["sha256"] for entry in report["packages"].values()}
    require(verified.get(installer.name) == sha256(installer), "UNVERIFIED")
    checked = run(["java", signer, "verify", installer, public_key])
    require(checked.returncode == 0, "UPDATER_SIGNATURE_INVALID")
    report.setdefault("signatures", {})[signature.name] = sha256(signature)
    Path(report_path).write_text(json.dumps(report, indent=1, sort_keys=True) + "\n")


def verified_files(reports):
    allowed = {}
    for report_path in reports:
        report = json.loads(Path(report_path).read_text())
        require(report.get("status") == "PASS", "UNVERIFIED")
        allowed.update({entry["name"]: entry["sha256"] for entry in report["packages"].values()})
        allowed.update(report.get("signatures", {}))
    return allowed


def release_assets(repo, tag):
    shown = run(["gh", "release", "view", tag, "--repo", repo, "--json", "assets"])
    require(shown.returncode == 0, "RELEASE_MISSING")
    return [asset["name"] for asset in json.loads(shown.stdout)["assets"]]


def downloaded_sha(repo, tag, name):
    with tempfile.TemporaryDirectory() as folder:
        fetched = run(["gh", "release", "download", tag, "--repo", repo, "--pattern", name, "--dir", folder])
        require(fetched.returncode == 0 and (Path(folder) / name).is_file(), "DOWNLOAD_FAILED")
        return sha256(Path(folder) / name)


def guarded_upload(repo, tag, reports, files):
    allowed = verified_files(reports)
    files = [Path(f) for f in files]
    require(files, "NOTHING_TO_UPLOAD")
    for path in files:
        require(allowed.get(path.name) == sha256(path), "UNVERIFIED")
    present = set(release_assets(repo, tag))
    uploaded, kept = [], []
    for path in files:
        if path.name in present:
            require(downloaded_sha(repo, tag, path.name) == sha256(path), "ASSET_DIFFERS")
            kept.append(path.name)
            continue
        sent = run(["gh", "release", "upload", tag, path, "--repo", repo])
        require(sent.returncode == 0, "UPLOAD_FAILED")
        uploaded.append(path.name)
    for path in files:
        require(downloaded_sha(repo, tag, path.name) == sha256(path), "DOWNLOAD_MISMATCH")
    return {"uploaded": uploaded, "already_identical": kept}


def verify_release(repo, tag, expected_path):
    expected = json.loads(Path(expected_path).read_text())
    names = release_assets(repo, tag)
    require(sorted(names) == sorted(expected), "RELEASE_LAYOUT")
    for name, digest in expected.items():
        require(downloaded_sha(repo, tag, name) == digest, "DOWNLOAD_MISMATCH")


def main(arguments):
    try:
        command = arguments[:1]
        if command == ["final-dmg"] and len(arguments) == 8:
            final_dmg(*arguments[1:])
        elif command == ["published-dmg"] and len(arguments) == 7:
            published_dmg(*arguments[1:])
        elif command == ["updater-key"] and len(arguments) == 2:
            print(updater_key(arguments[1]))
        elif command == ["record-signature"] and len(arguments) == 5:
            record_signature(*arguments[1:])
        elif command == ["upload"] and len(arguments) >= 6 and "--" in arguments:
            split = arguments.index("--")
            print(json.dumps(guarded_upload(arguments[1], arguments[2], arguments[3:split], arguments[split + 1:])))
        elif command == ["verify-release"] and len(arguments) == 4:
            verify_release(*arguments[1:])
        else:
            raise Rejected("USAGE")
    except (Rejected, OSError, ValueError, KeyError) as error:
        print(f"RELEASE_ASSET_REJECTED {error}", file=sys.stderr)
        return 2
    print("RELEASE_ASSET_PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
