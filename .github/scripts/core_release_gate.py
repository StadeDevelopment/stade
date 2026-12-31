import hashlib
import json
import os
import platform
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path

FROZEN_CORE_REVISION = "824034e47f7a1c3993df8bed11c21a822aa5b980"
CORE_PUBLIC_COMMIT = "21da6cfe459b8dffbc21d7d9aa261036820a5a00"
CORE_TREE = "81c49e40b64ea2940d5a33cfa760cb4e4cd9da48"
CORE_SOURCE_ARCHIVE_SHA256 = "2837cca19bfad98e93a3101999e2fb5ec0216b81c153e744fe2b1a9e47e24110"
CARGO_LOCK_SHA256 = "12dc859a4546ad59b7305c04e2636af9bb0eeb6908aae011a6af1272b852f961"
BINDINGS_SHA256 = "1c9e44117e19ac7e7532630300dcb2b062d51cbb0b0c9303b389cf0993b47976"
LOADER_SHA256 = "aef1b72303384b110fba0b6be6595a8f630ecac7cb517936a49547de8d7a6625"
RUST = "1.98.1"
UNIFFI = "0.31.0"
FFI_EXPORTS = 209
WINDOWS_REPRODUCIBLE_LINK = "-C link-arg=/Brepro -C link-arg=/PDBALTPATH:stade_core_ffi.pdb"
TARGETS = {
    "windows": {"system": "Windows", "machine": "x86_64", "library": "stade_core_ffi.dll", "packages": (".exe",),
                "tor": "windows-x86_64"},
    "linux": {"system": "Linux", "machine": "x86_64", "library": "libstade_core_ffi.so", "packages": (".deb", ".rpm"),
              "tor": "linux-x86_64"},
    "macos": {"system": "Darwin", "machine": "arm64", "library": "libstade_core_ffi.dylib", "packages": (".dmg",),
              "tor": "macos-aarch64"},
    "macos-x64": {"system": "Darwin", "machine": "x86_64", "library": "libstade_core_ffi.dylib", "packages": (".dmg",),
                  "tor": "macos-x86_64", "cargo_target": "x86_64-apple-darwin", "deployment_target": "11.0"},
}
ARCHITECTURE_VARIABLE = "STADE_MACOS_ARCHITECTURE"
PRODUCTS = {
    "stade": {"crypto_class": "dev/stade/crypto/PlatformCryptoKt.class"},
    "wault": {"crypto_class": "net/wault/crypto/PlatformCryptoKt.class"},
}
CORE_MARKERS = (b"CoreProductCrypto", b"dev/stade/core/PackagedCoreNative")
LEGACY_MARKERS = (b"JvmCrypto", b"JvmPqCrypto")
MINIMUM_PACKAGE_BYTES = 10 * 1024 * 1024
OLE_SIGNATURE = bytes.fromhex("d0cf11e0a1b11ae1")
MACH_O_64_MAGIC = 0xFEEDFACF
LC_SEGMENT_64 = 0x19
LC_CODE_SIGNATURE = 0x1D
LC_SYMTAB = 0x2
CODE_SIGNATURE_ALIGNMENT = 16
SMOKE_SOURCE = Path(__file__).resolve().parent / "CoreSmoke.java"


class GateFailure(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise GateFailure(reason)


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def current_target():
    found = [name for name, target in TARGETS.items() if target["system"] == platform.system()]
    if platform.system() == "Darwin":
        architecture = os.environ.get(ARCHITECTURE_VARIABLE) or platform.machine()
        found = [name for name in found if TARGETS[name]["machine"] == architecture]
    require(len(found) == 1, f"unsupported build platform {platform.system()} {platform.machine()}")
    return found[0]


def is_macos(target):
    return TARGETS[target]["system"] == "Darwin"


def git(core, *arguments):
    return subprocess.check_output(["git", "-C", str(core), *arguments], text=True).strip()


def machine_of(data):
    if data[:4] == b"\x7fELF":
        return {62: "x86_64", 183: "arm64"}.get(struct.unpack_from("<H", data, 18)[0], "elf-other")
    if data[:2] == b"MZ":
        pe = struct.unpack_from("<I", data, 0x3C)[0]
        if data[pe:pe + 4] != b"PE\0\0":
            return None
        return {0x8664: "x86_64", 0xAA64: "arm64", 0x14C: "x86"}.get(struct.unpack_from("<H", data, pe + 4)[0], "pe-other")
    if data[:4] == b"\xcf\xfa\xed\xfe":
        return {0x01000007: "x86_64", 0x0100000C: "arm64"}.get(struct.unpack_from("<I", data, 4)[0], "macho-other")
    if data[:4] == b"\xca\xfe\xba\xbe":
        count = struct.unpack_from(">I", data, 4)[0]
        if count > 8:
            return None
        cpus = sorted({0x01000007: "x86_64", 0x0100000C: "arm64"}.get(struct.unpack_from(">I", data, 8 + 20 * i)[0], "macho-other")
                      for i in range(count))
        return "+".join(cpus)
    return None


def machine(path):
    with open(path, "rb") as handle:
        data = handle.read(4096)
    try:
        return machine_of(data)
    except struct.error:
        return "unparsable"


def carries_code_signature(data):
    commands, position = struct.unpack_from("<I", data, 16)[0], 32
    for _ in range(commands):
        command, size = struct.unpack_from("<II", data, position)
        if command == LC_CODE_SIGNATURE:
            return True
        position += size
    return False


def mach_o_code_identity(data):
    with tempfile.TemporaryDirectory() as folder:
        copy = Path(folder) / "libstade_core_ffi.dylib"
        copy.write_bytes(data)
        checked = subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(copy)], capture_output=True, text=True)
        require(checked.returncode == 0, "Core library code signature is invalid")
        subprocess.run(["/usr/bin/codesign", "--remove-signature", str(copy)], check=True, capture_output=True)
        return unsigned_code_identity(copy.read_bytes())


def without_signature_padding(data):
    position, strings_end, linkedit = 32, None, None
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        command, size = struct.unpack_from("<II", data, position)
        if command == LC_SYMTAB:
            strings_end = sum(struct.unpack_from("<II", data, position + 16))
        if command == LC_SEGMENT_64 and data[position + 8:position + 24].rstrip(b"\0") == b"__LINKEDIT":
            linkedit = position
        position += size
    if strings_end is None or linkedit is None:
        return bytes(data)
    start, length = struct.unpack_from("<QQ", data, linkedit + 40)
    padding = data[strings_end:]
    if start + length != len(data) or not 0 < len(padding) < CODE_SIGNATURE_ALIGNMENT or any(padding):
        return bytes(data)
    trimmed = bytearray(data[:strings_end])
    struct.pack_into("<Q", trimmed, linkedit + 48, strings_end - start)
    return bytes(trimmed)


def unsigned_code_identity(data):
    stripped = bytearray(without_signature_padding(data))
    magic, _, _, _, commands, _, _, _ = struct.unpack_from("<IiiIIIII", stripped, 0)
    require(magic == MACH_O_64_MAGIC, "Core library is not a 64-bit Mach-O file")
    position, linkedit = 32, 0
    for _ in range(commands):
        command, size = struct.unpack_from("<II", stripped, position)
        require(command != LC_CODE_SIGNATURE, "Core library still carries a code signature")
        if command == LC_SEGMENT_64 and stripped[position + 8:position + 24].rstrip(b"\0") == b"__LINKEDIT":
            vmsize, _, filesize = struct.unpack_from("<QQQ", stripped, position + 32)
            require(vmsize >= filesize, "Core library __LINKEDIT mapping is smaller than its contents")
            struct.pack_into("<Q", stripped, position + 32, 0)
            linkedit += 1
        position += size
    require(linkedit == 1, "Core library has no single __LINKEDIT segment")
    return hashlib.sha256(stripped).hexdigest()


def seal_macos_library(library):
    linked = library.read_bytes()
    if carries_code_signature(linked):
        linker_code = mach_o_code_identity(linked)
        subprocess.run(["/usr/bin/codesign", "--remove-signature", str(library)], check=True, capture_output=True)
    else:
        linker_code = unsigned_code_identity(linked)
    subprocess.run(["/usr/bin/codesign", "--sign", "-", "--options", "runtime", "--force", str(library)], check=True,
                   capture_output=True)
    require(mach_o_code_identity(library.read_bytes()) == linker_code, "ad-hoc runtime signature changed the Core code")


def library_exports(library, target):
    data = library.read_bytes()
    if target == "windows":
        pe = struct.unpack_from("<I", data, 0x3C)[0]
        sections = struct.unpack_from("<H", data, pe + 6)[0]
        optional_size = struct.unpack_from("<H", data, pe + 20)[0]
        optional = pe + 24
        require(struct.unpack_from("<H", data, optional)[0] == 0x20B, "Core library is not PE32+")
        export_rva = struct.unpack_from("<I", data, optional + 112)[0]
        table = optional + optional_size
        rows = [struct.unpack_from("<8sIIII", data, table + 40 * i) for i in range(sections)]

        def offset(rva):
            for _, size, address, raw_size, raw in rows:
                if address <= rva < address + max(size, raw_size):
                    return raw + rva - address
            raise GateFailure("PE export outside sections")

        base = offset(export_rva)
        count, names = struct.unpack_from("<I", data, base + 24)[0], struct.unpack_from("<I", data, base + 32)[0]
        symbols = set()
        for index in range(count):
            start = offset(struct.unpack_from("<I", data, offset(names) + 4 * index)[0])
            symbols.add(data[start:data.index(b"\0", start)].decode())
        return symbols
    if target == "linux":
        output = subprocess.check_output(["nm", "-D", "--defined-only", str(library)], text=True)
        return {line.split()[-1] for line in output.splitlines() if line.strip()}
    output = subprocess.check_output(["nm", "-gU", str(library)], text=True)
    return {line.split()[-1].lstrip("_") for line in output.splitlines() if line.strip()}


def build_core(core, report_path):
    target = current_target()
    core = core.resolve()
    require(Path(git(core, "rev-parse", "--show-toplevel")).resolve() == core, "Core source is not a standalone checkout")
    commit = git(core, "rev-parse", "HEAD")
    require(commit == CORE_PUBLIC_COMMIT, f"Core revision {commit} is not the published Core commit")
    tree = git(core, "rev-parse", "HEAD^{tree}")
    require(tree == CORE_TREE, f"Core tree {tree} is not the Frozen Core {FROZEN_CORE_REVISION} tree")
    require(not git(core, "status", "--porcelain", "--untracked-files=all", "--", ".", ":(exclude)target"),
            "Core checkout has local changes")
    require(sha256(core / "Cargo.lock") == CARGO_LOCK_SHA256, "Core Cargo.lock differs")
    output = core / "target"
    environment = dict(os.environ, CARGO_TARGET_DIR=str(output), SOURCE_DATE_EPOCH="1780000000")
    environment.pop("RUSTFLAGS", None)
    environment.pop("CARGO_ENCODED_RUSTFLAGS", None)
    if target == "windows":
        environment["RUSTFLAGS"] = WINDOWS_REPRODUCIBLE_LINK
    command = ["cargo", f"+{RUST}", "build", "--release", "--locked", "-p", "stade-core-ffi", "--features", "bindgen"]
    built = output / "release"
    cargo_target = TARGETS[target].get("cargo_target")
    if cargo_target:
        environment["MACOSX_DEPLOYMENT_TARGET"] = TARGETS[target]["deployment_target"]
        command += ["--target", cargo_target]
        built = output / cargo_target / "release"
    subprocess.run(command, cwd=core, env=environment, check=True)
    library = output / "release" / TARGETS[target]["library"]
    if cargo_target:
        library.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(built / library.name, library)
    generated = output / "generated/kotlin"
    shutil.rmtree(generated, ignore_errors=True)
    bindgen = built / ("stade-core-bindgen.exe" if target == "windows" else "stade-core-bindgen")
    subprocess.run([str(bindgen), "generate", "--metadata-no-deps", "--no-format", "--language", "kotlin",
                    "--out-dir", str(generated), str(library)], cwd=core, check=True)
    bindings = generated / "dev/stade/core/stade_core_ffi.kt"
    loader = generated / "dev/stade/core/PackagedCoreNative.kt"
    shutil.copyfile(core / "kotlin/PackagedCoreNative.kt", loader)
    if is_macos(target):
        seal_macos_library(library)
    exports = sorted(s for s in library_exports(library, target) if s.lower().startswith(("ffi_", "uniffi_")))
    report = {
        "frozen_core_revision": FROZEN_CORE_REVISION, "core_public_commit": commit, "core_tree": tree,
        "core_source_archive_sha256": CORE_SOURCE_ARCHIVE_SHA256, "cargo_lock_sha256": CARGO_LOCK_SHA256,
        "target": target, "machine": machine(library), "library": library.name, "library_sha256": sha256(library),
        "bindings_sha256": sha256(bindings), "loader_sha256": sha256(loader), "ffi_exports": len(exports),
        "rustc": subprocess.check_output(["rustc", f"+{RUST}", "--version"], text=True).strip(), "uniffi": UNIFFI,
        "rustflags": environment.get("RUSTFLAGS", ""),
    }
    if is_macos(target):
        report["library_code_sha256"] = mach_o_code_identity(library.read_bytes())
    Path(report_path).parent.mkdir(parents=True, exist_ok=True)
    Path(report_path).write_text(json.dumps(report, indent=1, sort_keys=True) + "\n")
    print(json.dumps(report, indent=1, sort_keys=True))
    expected_machine = TARGETS[target]["machine"]
    require(report["machine"] == expected_machine, f"Core library architecture {report['machine']} is not {expected_machine}")
    require(report["bindings_sha256"] == BINDINGS_SHA256, "Core Kotlin bindings differ from the Frozen Core bindings")
    require(report["loader_sha256"] == LOADER_SHA256, "Core Kotlin loader differs")
    require(report["ffi_exports"] == FFI_EXPORTS, f"Core FFI export count {report['ffi_exports']}")
    (output / "kotlin-provenance.properties").write_text("\n".join([
        f"revision={FROZEN_CORE_REVISION}", f"rust={report['rustc']}", f"uniffi={UNIFFI}",
        f"library_sha256={report['library_sha256']}", f"bindings_sha256={BINDINGS_SHA256}",
        f"loader_sha256={LOADER_SHA256}", f"cargo_lock_sha256={CARGO_LOCK_SHA256}"]) + "\n")


def approved_core(record_path, tag, report_path):
    record = json.loads(Path(record_path).read_text()).get(tag)
    require(record is not None, f"no approved macOS Core record for {tag}")
    target = current_target()
    require(is_macos(target), "approved Core records describe macOS packages only")
    require(tag.endswith("-x86_64") == (target == "macos-x64"), f"record {tag} does not belong to {target}")
    library, code = record.get("core_library_sha256", ""), record.get("core_library_code_sha256", "")
    require(all(len(value) == 64 and set(value) <= set("0123456789abcdef") for value in (library, code)),
            "approved Core record hashes are malformed")
    report = {
        "frozen_core_revision": FROZEN_CORE_REVISION, "core_public_commit": CORE_PUBLIC_COMMIT, "core_tree": CORE_TREE,
        "core_source_archive_sha256": CORE_SOURCE_ARCHIVE_SHA256, "cargo_lock_sha256": CARGO_LOCK_SHA256,
        "target": target, "machine": TARGETS[target]["machine"], "library": TARGETS[target]["library"],
        "library_sha256": library, "library_code_sha256": code, "bindings_sha256": BINDINGS_SHA256,
        "loader_sha256": LOADER_SHA256, "ffi_exports": FFI_EXPORTS, "uniffi": UNIFFI,
        "source": f"approved release record {Path(record_path).name} for {tag}",
    }
    Path(report_path).parent.mkdir(parents=True, exist_ok=True)
    Path(report_path).write_text(json.dumps(report, indent=1, sort_keys=True) + "\n")
    print(json.dumps(report, indent=1, sort_keys=True))


def load_core_report(path, target):
    report = json.loads(Path(path).read_text())
    require(report.get("target") == target, f"Core report is for {report.get('target')}, not {target}")
    require(report.get("core_tree") == CORE_TREE and report.get("core_public_commit") == CORE_PUBLIC_COMMIT,
            "Core report does not describe the published Frozen Core source")
    require(report.get("machine") == TARGETS[target]["machine"], "Core report architecture differs")
    require(report.get("bindings_sha256") == BINDINGS_SHA256 and report.get("loader_sha256") == LOADER_SHA256,
            "Core report bindings differ")
    require(len(report.get("library_sha256", "")) == 64, "Core report has no library hash")
    return report


def embedded_msi(data):
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    require(data[pe:pe + 4] == b"PE\0\0", "installer is not a PE file")
    sections, optional_size = struct.unpack_from("<H", data, pe + 6)[0], struct.unpack_from("<H", data, pe + 20)[0]
    optional = pe + 24
    directories = optional + (112 if struct.unpack_from("<H", data, optional)[0] == 0x20B else 96)
    resource_rva = struct.unpack_from("<I", data, directories + 2 * 8)[0]
    table = optional + optional_size
    mapping = []
    for index in range(sections):
        entry = table + index * 40
        virtual_size, virtual_address, raw_size, raw_pointer = struct.unpack_from("<IIII", data, entry + 8)
        mapping.append((virtual_address, max(virtual_size, raw_size), raw_pointer))

    def offset(rva):
        for start, size, raw in mapping:
            if start <= rva < start + size:
                return raw + rva - start
        raise GateFailure("installer resource outside sections")

    base = offset(resource_rva)
    leaves = []

    def walk(directory, depth):
        named, identified = struct.unpack_from("<HH", data, base + directory + 12)
        for index in range(named + identified):
            _, child = struct.unpack_from("<II", data, base + directory + 16 + index * 8)
            if child & 0x80000000 and depth < 3:
                walk(child & 0x7FFFFFFF, depth + 1)
            elif not child & 0x80000000:
                rva, size = struct.unpack_from("<II", data, base + child)
                leaves.append(data[offset(rva):offset(rva) + size])

    walk(0, 1)
    found = [leaf for leaf in leaves if leaf.startswith(OLE_SIGNATURE)]
    require(len(found) == 1, f"expected one embedded MSI, found {len(found)}")
    return found[0]


def extract(package, destination):
    if package.suffix == ".exe":
        msi = destination / "embedded.msi"
        msi.write_bytes(embedded_msi(package.read_bytes()))
        subprocess.run(["msiexec", "/a", str(msi), "/qn", f"TARGETDIR={destination / 'image'}"], check=True, timeout=900)
        msi.unlink()
        return destination / "image"
    if package.suffix == ".deb":
        subprocess.run(["dpkg-deb", "-x", str(package), str(destination)], check=True)
        return destination
    if package.suffix == ".rpm":
        payload = subprocess.run(["rpm2cpio", str(package)], check=True, capture_output=True).stdout
        subprocess.run(["cpio", "-idm", "--quiet", "--no-absolute-filenames"], input=payload, cwd=destination, check=True)
        return destination
    mount = destination / "mount"
    mount.mkdir()
    subprocess.run(["hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", str(mount), str(package)],
                   check=True, capture_output=True)
    try:
        bundles = [p for p in mount.iterdir() if p.suffix == ".app" and not p.is_symlink()]
        require(len(bundles) == 1, f"expected one application bundle in the disk image, found {len(bundles)}")
        copy = destination / "image" / bundles[0].name
        copy.parent.mkdir()
        subprocess.run(["/usr/bin/ditto", str(bundles[0]), str(copy)], check=True)
    finally:
        subprocess.run(["hdiutil", "detach", str(mount)], check=True, capture_output=True)
    return copy


def application_jars(root):
    return [p for p in root.rglob("*.jar") if p.is_file() and not p.is_symlink()]


def jar_manifest(path):
    with zipfile.ZipFile(path) as archive:
        rows = sorted(f"{info.filename}\0{hashlib.sha256(archive.read(info)).hexdigest()}"
                      for info in archive.infolist() if not info.is_dir())
    return hashlib.sha256("\n".join(rows).encode()).hexdigest(), len(rows)


def content_manifest(root):
    files, jars = {}, {}
    for path in sorted(p for p in root.rglob("*") if p.is_file() and not p.is_symlink()):
        name = path.relative_to(root).as_posix()
        files[name] = {"sha256": sha256(path), "size": path.stat().st_size}
        kind = machine(path)
        if kind:
            files[name]["machine"] = kind
        if path.suffix == ".jar":
            digest, entries = jar_manifest(path)
            jars[name] = {"entries": entries, "normalized_sha256": digest}
    summary = hashlib.sha256("\n".join(f"{name}\0{jars[name]['normalized_sha256'] if name in jars else row['sha256']}"
                                       for name, row in files.items()).encode()).hexdigest()
    return {"files": files, "jars": jars, "normalized_sha256": summary}


def scan_application(root, product, target, core):
    failures = []
    expected = TARGETS[target]
    natives, core_libraries, core_codes, provenance, tor, crypto = {}, {}, {}, [], set(), []
    for path in (p for p in root.rglob("*") if p.is_file() and not p.is_symlink()):
        kind = machine(path)
        if kind:
            natives[path.relative_to(root).as_posix()] = kind
    for jar in application_jars(root):
        with zipfile.ZipFile(jar) as archive:
            for name in archive.namelist():
                leaf = name.rsplit("/", 1)[-1]
                if name.startswith("stade-core-native/"):
                    if leaf == expected["library"]:
                        library_bytes = archive.read(name)
                        core_libraries[f"{jar.name}!/{name}"] = hashlib.sha256(library_bytes).hexdigest()
                        if is_macos(target) and core.get("library_code_sha256"):
                            core_codes[f"{jar.name}!/{name}"] = mach_o_code_identity(library_bytes)
                    elif leaf == "provenance.properties":
                        provenance.append(archive.read(name).decode())
                    elif leaf.startswith(("stade_core_ffi", "libstade_core_ffi")):
                        failures.append(f"foreign Core library {jar.name}!/{name}")
                elif leaf.startswith(("stade_core_ffi", "libstade_core_ffi")) and not name.endswith("/"):
                    failures.append(f"Core library outside the staged location {jar.name}!/{name}")
                if name.startswith("tor/") and name.count("/") >= 2 and not name.endswith("/"):
                    tor.add(name.split("/")[1])
                    if leaf in ("tor", "tor.exe"):
                        natives[f"{jar.name}!/{name}"] = machine_of(archive.read(name)[:4096]) or "unknown"
                if name == PRODUCTS[product]["crypto_class"]:
                    crypto.append(archive.read(name))
    if len(core_libraries) != 1:
        failures.append(f"expected one packaged Core library, found {len(core_libraries)}")
    elif next(iter(core_libraries.values())) != core["library_sha256"] and \
            list(core_codes.values()) != [core.get("library_code_sha256")]:
        failures.append("packaged Core library is not the library built from the verified Core source")
    if len(provenance) != 1 or f"library_sha256={core['library_sha256']}" not in provenance[0].splitlines() \
            or f"revision={FROZEN_CORE_REVISION}" not in provenance[0].splitlines():
        failures.append("packaged Core provenance missing or different")
    if len(crypto) != 1:
        failures.append(f"expected one platform crypto selector, found {len(crypto)}")
    elif not all(marker in crypto[0] for marker in CORE_MARKERS) or any(marker in crypto[0] for marker in LEGACY_MARKERS):
        failures.append("legacy desktop crypto implementation selected instead of Stade Core")
    if sorted(tor) != [expected["tor"]]:
        failures.append(f"Tor platforms {sorted(tor)} are not exactly {expected['tor']}")
    allowed = {expected["machine"]} | ({"arm64+x86_64"} if is_macos(target) else set())
    foreign = sorted(name for name, kind in natives.items() if kind not in allowed and not name.endswith(".jar"))
    if foreign:
        failures.append(f"native files for another architecture {foreign[:5]}")
    return {"core_libraries": core_libraries, "core_library_code": core_codes, "tor_platforms": sorted(tor), "native_architectures": natives}, failures


def launcher(root):
    configs = [p for p in root.rglob("*.cfg") if "app.mainclass=" in p.read_text(errors="replace")]
    require(len(configs) == 1, f"launcher configs={len(configs)}")
    name = configs[0].stem
    launchers = [p for p in root.rglob(name + (".exe" if os.name == "nt" else "")) if p.is_file() and p.parent != configs[0].parent]
    require(len(launchers) == 1, f"launchers={len(launchers)}")
    return configs[0], launchers[0]


def codesign_failure(bundle):
    result = subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(bundle)], capture_output=True, text=True)
    return None if result.returncode == 0 else (result.stderr.strip().splitlines() or ["codesign verify failed"])[-1]


def core_smoke(root, classes):
    bundle = root.suffix == ".app"
    if bundle:
        require(codesign_failure(root) is None, "application bundle signature invalid; launcher not run")
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as folder:
        copy = Path(folder) / (root.name if bundle else "image")
        shutil.copytree(root, copy, symlinks=True)
        config, executable = launcher(copy)
        home = Path(folder) / "home"
        home.mkdir()
        lines = [line for line in config.read_text().splitlines() if not line.startswith("app.mainclass=")]
        position = lines.index("[Application]") + 1
        lines[position:position] = [f"app.classpath={classes.as_posix()}", "app.mainclass=CoreSmoke"]
        if "[JavaOptions]" not in lines:
            lines.append("[JavaOptions]")
        lines.insert(lines.index("[JavaOptions]") + 1, f"java-options=-Djava.io.tmpdir={home.as_posix()}")
        config.write_text("\n".join(lines) + "\n")
        if bundle:
            require(codesign_failure(copy) is not None, "launcher configuration change was not detected by the bundle seal")
            subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", str(copy)], check=True, capture_output=True)
            require(codesign_failure(copy) is None, "temporary smoke copy could not be resealed")
        result_file = Path(folder) / "smoke.txt"
        result = subprocess.run([str(executable), str(result_file)], capture_output=True, text=True, timeout=300)
        line = result_file.read_text().strip() if result_file.is_file() else ""
    require(result.returncode == 0 and line.startswith("CORE_SMOKE_OK"), "Core FFI smoke on the packaged runtime failed")
    return line


def start_smoke(root, seconds):
    _, executable = launcher(root)
    command = [str(executable)]
    if os.name != "nt" and platform.system() != "Darwin" and not os.environ.get("DISPLAY"):
        require(shutil.which("xvfb-run") is not None, "no display server for the application start test")
        command = ["xvfb-run", "-a", *command]
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as home:
        environment = dict(os.environ)
        if command[0] == "xvfb-run":
            environment["SKIKO_RENDER_API"] = "SOFTWARE"
        for key in ("HOME", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME",
                    "XDG_STATE_HOME", "TMP", "TEMP"):
            environment[key] = home
        log = Path(home) / "launcher.log"
        with open(log, "w") as output:
            process = subprocess.Popen(command, cwd=home, env=environment, stdout=output, stderr=subprocess.STDOUT,
                                       start_new_session=os.name != "nt")
            deadline = time.time() + seconds
            while time.time() < deadline and process.poll() is None:
                time.sleep(1)
            alive = process.poll() is None
            if os.name == "nt":
                subprocess.run(["taskkill", "/T", "/F", "/PID", str(process.pid)], capture_output=True)
            elif alive:
                os.killpg(process.pid, 15)
            try:
                process.wait(timeout=30)
            except subprocess.TimeoutExpired:
                if os.name != "nt":
                    os.killpg(process.pid, 9)
                process.wait(timeout=30)
        text = log.read_text(errors="replace")
        crashes = sorted(str(p.relative_to(home)) for p in Path(home).rglob("hs_err_pid*.log"))
    problems = [line.strip() for line in text.splitlines() if "Exception" in line or "Error:" in line or "FATAL" in line][:5]
    require(alive and not crashes and not problems, f"application did not stay up: crashes={crashes} problems={problems}")
    return {"seconds": seconds, "alive_at_deadline": alive}


def compile_smoke(folder):
    javac = Path(os.environ["JAVA_HOME"]) / "bin" / ("javac.exe" if os.name == "nt" else "javac")
    subprocess.run([str(javac), "--release", "17", "-d", str(folder), str(SMOKE_SOURCE)], check=True)
    return folder


def verify_packages(product, core_report, report_path, package_files, start_seconds=45):
    require(product in PRODUCTS, f"unknown product {product}")
    target = current_target()
    core = load_core_report(core_report, target)
    packages = [Path(p) for p in package_files]
    report = {"product": product, "target": target, "core": core, "packages": {}, "status": "FAIL"}
    try:
        found = {suffix: [p for p in packages if p.suffix == suffix] for suffix in TARGETS[target]["packages"]}
        unexpected = [p.name for p in packages if p.suffix not in TARGETS[target]["packages"]]
        require(not unexpected, f"unexpected package files {unexpected}")
        for suffix, matching in found.items():
            require(len(matching) == 1, f"expected exactly one {suffix} package, found {len(matching)}")
        with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as smoke_folder:
            classes = compile_smoke(Path(smoke_folder))
            for suffix, (package,) in found.items():
                require(package.is_file() and package.stat().st_size >= MINIMUM_PACKAGE_BYTES, f"{package.name} is missing or too small")
                entry = {"name": package.name, "sha256": sha256(package), "size": package.stat().st_size}
                report["packages"][suffix] = entry
                with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as folder:
                    root = extract(package, Path(folder))
                    entry["content_manifest"] = content_manifest(root)
                    scanned, failures = scan_application(root, product, target, core)
                    entry.update(scanned)
                    require(not failures, f"{package.name}: " + "; ".join(failures))
                    entry["core_smoke"] = core_smoke(root, classes)
                    entry["normal_start"] = start_smoke(root, start_seconds)
        report["status"] = "PASS"
    except (GateFailure, subprocess.CalledProcessError, subprocess.TimeoutExpired, OSError, ValueError, struct.error,
            zipfile.BadZipFile) as error:
        report["failure"] = f"{type(error).__name__}: {error}"
    Path(report_path).parent.mkdir(parents=True, exist_ok=True)
    Path(report_path).write_text(json.dumps(report, indent=1, sort_keys=True) + "\n")
    print(json.dumps({k: v for k, v in report.items() if k in ("product", "target", "status", "failure")}, indent=1))
    require(report["status"] == "PASS", report.get("failure", "package verification failed"))


def verify_manifest(report_path, package_files):
    report = json.loads(Path(report_path).read_text())
    require(report.get("status") == "PASS", "package report did not pass")
    expected = {entry["name"]: entry["sha256"] for entry in report["packages"].values()}
    actual = {Path(p).name: sha256(p) for p in package_files}
    require(actual == expected, f"release files differ from the verified packages: {sorted(set(actual) ^ set(expected))}")


def main(arguments):
    try:
        if arguments[:1] == ["core"] and len(arguments) == 3:
            build_core(Path(arguments[1]), arguments[2])
        elif arguments[:1] == ["packages"] and len(arguments) >= 4:
            verify_packages(arguments[1], arguments[2], arguments[3], arguments[4:])
        elif arguments[:1] == ["approved-core"] and len(arguments) == 4:
            approved_core(arguments[1], arguments[2], arguments[3])
        elif arguments[:1] == ["release-files"] and len(arguments) >= 2:
            verify_manifest(arguments[1], arguments[2:])
        else:
            raise GateFailure("usage: core <core-dir> <report> | packages <product> <core-report> <report> <files...> | "
                              "release-files <report> <files...> | approved-core <record> <tag> <report>")
    except (GateFailure, subprocess.CalledProcessError, OSError, ValueError, KeyError) as error:
        print(f"CORE_RELEASE_GATE_BLOCKED {error}", file=sys.stderr)
        return 2
    print("CORE_RELEASE_GATE_PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
