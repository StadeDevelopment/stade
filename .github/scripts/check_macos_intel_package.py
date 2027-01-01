import hashlib
import json
import plistlib
import re
import struct
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

PRODUCTS = {
    "dev.stade.app": {"name": "Stade", "pins": "composeApp/src/desktopMain/kotlin/dev/stade/transport/tor/MacTorBinaryVerifier.kt", "opus": True, "profile": True},
    "net.wault.app": {"name": "Wault", "pins": "composeApp/src/desktopMain/kotlin/net/wault/transport/tor/MacTorBinaryVerifier.kt", "opus": False, "profile": True},
    "dev.stade.beemio": {"name": "Beemio", "pins": None, "opus": False, "profile": False},
}
UPSTREAM_TOR = {
    "tor/tor": "e249a521aa5b0ff44a39c1dc4b5707ae8cb109d8a26c637b6acbbf6832bf2f14",
    "tor/libevent-2.1.7.dylib": "38aea0316e01e1fc52a15941bf523c8bc018ca90655cfa90de568b4a86a82b4b",
    "tor/pluggable_transports/lyrebird": "14b953cb65813857b1492d64ce48a4e981d7d5bff9bc67fa3a899c33daa20fcf",
}
UPSTREAM_TOR_CODE = {
    "tor/tor": "376f249fe50bef9fb6a5f3e0f50ee59b006eb84b36ff0c3446b26a61fc10dae7",
    "tor/libevent-2.1.7.dylib": "49536db49c1e3015038b410c618b37a342828f71a5a7b6f209ac33af24fafc5d",
    "tor/pluggable_transports/lyrebird": "ff59a675014d76d247ac89b327f959b2f46822d4043166a008a646ecf78d034a",
}
MINIMUM_SYSTEM = "11.0"
CORE = "stade-core-native/"
OPUS = "dev/stade/audio/native/"
OPUS_LIBRARY = "desktop/macos-x64/libstade_opus.dylib"
REQUIRED_NATIVES = {
    "JNA": "com/sun/jna/darwin-x86-64/libjnidispatch.jnilib",
    "SQLite": "org/sqlite/native/Mac/x86_64/libsqlitejdbc.dylib",
}
THIN_MAGIC = b"\xcf\xfa\xed\xfe"
LC_SEGMENT_64 = 0x19


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def architecture(data):
    if data[:4] == THIN_MAGIC:
        return {0x01000007: "x86_64", 0x0100000C: "arm64"}.get(struct.unpack_from("<I", data, 4)[0], "other")
    if data[:4] == b"\xca\xfe\xba\xbe" and struct.unpack_from(">I", data, 4)[0] <= 8:
        return "universal"
    return None


def without_signature(data):
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "native"
        path.write_bytes(data)
        subprocess.run(["/usr/bin/codesign", "--remove-signature", str(path)], check=True, capture_output=True)
        stripped = bytearray(path.read_bytes())
    position = 32
    for _ in range(struct.unpack_from("<I", stripped, 16)[0]):
        command, size = struct.unpack_from("<II", stripped, position)
        if command == LC_SEGMENT_64 and stripped[position + 8:position + 24].rstrip(b"\0") == b"__LINKEDIT":
            struct.pack_into("<Q", stripped, position + 32, 0)
        position += size
    return bytes(stripped)


def intel_pins(source):
    block = re.search(r"val macosX86_64 = listOf\((.*?)\n    \)", source, re.DOTALL)
    return dict(re.findall(r'MacTorPin\(\s*"([^"]+)",\s*"([0-9a-f]{64})"', block.group(1))) if block else {}


def packaged_entries(app):
    entries, duplicates = {}, []
    for jar in sorted((app / "Contents/app").glob("*.jar")):
        with zipfile.ZipFile(jar) as archive:
            for name in archive.namelist():
                wanted = name.startswith((CORE, "tor/", OPUS)) or name in REQUIRED_NATIVES.values()
                if not wanted or name.endswith("/"):
                    continue
                if name in entries:
                    duplicates.append(name)
                entries[name] = archive.read(name)
    return entries, duplicates


def bundle_problems(app, info):
    problems = []
    if info.get("LSMinimumSystemVersion") != MINIMUM_SYSTEM:
        problems.append(f"LSMinimumSystemVersion is {info.get('LSMinimumSystemVersion')}, expected {MINIMUM_SYSTEM}")
    launcher = app / "Contents/MacOS" / info["CFBundleExecutable"]
    for path in app.rglob("*"):
        if path.is_file() and not path.is_symlink():
            with path.open("rb") as stream:
                kind = architecture(stream.read(64))
            if kind not in (None, "x86_64", "universal"):
                problems.append(f"{path.relative_to(app)} is {kind}")
            if path == launcher and kind != "x86_64":
                problems.append("the launcher is not x86_64")
    if not (app / "Contents/app/libskiko-macos-x64.dylib").is_file():
        problems.append("the x86_64 Skiko library is missing")
    sealed = subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], capture_output=True, text=True)
    if sealed.returncode != 0:
        problems.append(f"the bundle signature does not verify: {sealed.stderr.strip()}")
    return problems


def core_problems(entries):
    library = entries.get(CORE + "libstade_core_ffi.dylib")
    checksum = entries.get(CORE + "sha256.txt", b"").decode("ascii", "replace").strip()
    if library is None:
        return ["the Stade Core library is missing"]
    problems = [] if architecture(library) == "x86_64" else ["the Stade Core library is not x86_64"]
    if sha256(library) != checksum:
        problems.append("the Stade Core library does not match its packaged SHA-256; the app would refuse it")
    return problems


def tor_problems(entries, pins, exact):
    platforms = sorted({name.split("/")[1] for name in entries if name.startswith("tor/")})
    problems = [] if platforms == ["macos-x86_64"] else [f"packaged Tor platforms are {platforms}"]
    if not pins:
        return problems + ["there are no x86_64 Tor pins"]
    for relative, expected in pins.items():
        data = entries.get(f"tor/macos-x86_64/{relative}")
        if data is None:
            problems.append(f"Tor file {relative} is missing")
        elif architecture(data) != "x86_64":
            problems.append(f"Tor file {relative} is not x86_64")
        elif sha256(data) != expected and (exact or sha256(without_signature(data)) != UPSTREAM_TOR_CODE.get(relative)):
            problems.append(f"Tor file {relative} does not match its pinned SHA-256")
    return problems


def opus_problems(entries, repository):
    data = entries.get(OPUS + OPUS_LIBRARY)
    manifest = entries.get(OPUS + "opus-native.sha256", b"").decode("ascii", "replace")
    packaged = {row.split()[1]: row.split()[0] for row in manifest.splitlines() if len(row.split()) == 2}
    signed = (repository / "native/opus/opus-native-macos-developer-id.sha256").read_text().splitlines()
    pinned = {row.split()[2]: row.split()[0] for row in signed if len(row.split()) == 3}
    if data is None:
        return ["the x86_64 Opus library is missing"]
    problems = [] if architecture(data) == "x86_64" else ["the packaged Opus library is not x86_64"]
    if sha256(data) != packaged.get(OPUS_LIBRARY):
        problems.append("the Opus library does not match its packaged SHA-256; the app would refuse it")
    if sha256(data) != pinned.get(OPUS_LIBRARY):
        problems.append("the Opus library is not the pinned Developer ID signed build")
    return problems


def check(app, repository):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    product = PRODUCTS.get(info.get("CFBundleIdentifier"))
    if product is None:
        return [f"unknown bundle identifier {info.get('CFBundleIdentifier')}"], {}
    entries, duplicates = packaged_entries(app)
    problems = [f"{name} is packaged twice" for name in duplicates]
    problems += bundle_problems(app, info)
    problems += core_problems(entries)
    pins = intel_pins((repository / product["pins"]).read_text()) if product["pins"] else UPSTREAM_TOR
    problems += tor_problems(entries, pins, product["pins"] is not None)
    if product["opus"]:
        problems += opus_problems(entries, repository)
    for label, name in REQUIRED_NATIVES.items():
        if name in entries and architecture(entries[name]) not in ("x86_64", "universal"):
            problems.append(f"the {label} library is not x86_64")
    if "com/sun/jna/darwin-x86-64/libjnidispatch.jnilib" not in entries:
        problems.append("the x86_64 JNA library is missing")
    if product["profile"]:
        profile = app / "Contents/embedded.provisionprofile"
        source = repository / f"composeApp/macos/{product['name']}.provisionprofile"
        if not profile.is_file() or profile.read_bytes() != source.read_bytes():
            problems.append("the embedded provisioning profile is missing or different")
    return problems, {name: sha256(data) for name, data in sorted(entries.items()) if architecture(data)}


def main(arguments):
    if len(arguments) not in (2, 3):
        print("usage: check_macos_intel_package.py <application bundle> <repository> [report]", file=sys.stderr)
        return 2
    problems, natives = check(Path(arguments[0]), Path(arguments[1]))
    if len(arguments) == 3:
        Path(arguments[2]).write_text(json.dumps({"status": "FAIL" if problems else "PASS", "problems": problems, "natives": natives}, indent=1) + "\n")
    for problem in problems:
        print(f"FAIL {problem}")
    if problems:
        return 1
    print("PASS the Intel package carries verified x86_64 natives")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
