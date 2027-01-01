#!/usr/bin/env python3
import hashlib
import json
import re
import shutil
import sys
from pathlib import Path

ios = Path(__file__).resolve().parent.parent
shared = ios.parent.parent / "apple-shared-tor"
sdk = shared / "Vendor" / "StadeCoreSDK"
android = ios.parent / "composeApp/src/androidMain/composeResources/files/licenses"
registry = sorted((Path.home() / ".cargo/registry/src").glob("*/"))
target = ios / "StadeKit/Sources/StadeKit/Resources/Licenses"
library = "lib/*/libstade_core_ffi.so"
artwork = {
    f"androidx.compose.material:material-icons-{part}:1.7.5": f"Material Icons ({part})" for part in ("core", "extended")
}
local = {"stade-core", "stade-core-ffi", "stade-keychain-add"}

tree = (sdk / "CARGO_DEPENDENCIES.txt").read_text()
crates = {
    f"{name}@{version}"
    for name, version in re.findall(r"([A-Za-z0-9_-]+) v(\d\S*)", tree)
    if name not in local
}
known = json.loads((android / "index.json").read_text())["entries"]
entries, texts = [], {}

for entry in known:
    is_crate = re.fullmatch(r"\S+@\S+", entry["coordinate"])
    if is_crate and entry["coordinate"] not in crates:
        continue
    drawn = artwork.get(entry["coordinate"])
    if library not in entry["distributed_in"] and entry["name"] != "Stade" and not drawn:
        continue
    kept = {key: entry[key] for key in ("name", "coordinate", "license", "texts", "attribution", "source") if key in entry}
    for digest in kept["texts"]:
        texts[digest] = (android / "texts" / f"{digest}.txt").read_bytes()
    if entry["name"] == "Stade":
        kept["coordinate"] = "stade-ios"
    if drawn:
        kept["name"] = drawn
        kept["source"] = "https://github.com/google/material-design-icons"
    entries.append(kept)

for coordinate in sorted(crates - {entry["coordinate"] for entry in entries}):
    name, version = coordinate.split("@")
    source = next(path for root in registry if (path := root / f"{name}-{version}").is_dir())
    files = sorted(path for path in source.iterdir() if re.match(r"(LICEN[CS]E|COPYING|NOTICE)", path.name, re.I))
    if not files:
        sys.exit(f"no licence text for {coordinate}")
    digests = []
    for path in files:
        contents = path.read_bytes()
        digest = hashlib.sha256(contents).hexdigest()
        texts[digest] = contents
        digests.append(digest)
    expression = re.search(r'^license = "([^"]+)"', (source / "Cargo.toml").read_text(), re.M).group(1)
    entries.append({
        "name": name,
        "coordinate": coordinate,
        "license": expression,
        "texts": digests,
        "source": f"https://crates.io/crates/{name}/{version}",
    })

linked = {"tor": ("Tor", "BSD-3-Clause"), "openssl": ("OpenSSL", "Apache-2.0"), "libevent": ("libevent", "BSD-3-Clause")}
for line in (shared / "Tor" / "SOURCES").read_text().splitlines():
    name, version, source = line.split("|")[:3]
    title, expression = linked[name]
    contents = (shared / "Vendor" / "CTor" / "licenses" / f"{name}.txt").read_bytes()
    digest = hashlib.sha256(contents).hexdigest()
    texts[digest] = contents
    entries.append({
        "name": title,
        "coordinate": f"{name}@{version}",
        "license": expression,
        "texts": [digest],
        "source": source,
    })

entries.sort(key=lambda entry: (entry["name"] not in ("Stade", "Stade Core"), entry["name"].lower(), entry["coordinate"]))
if target.exists():
    shutil.rmtree(target)
(target / "texts").mkdir(parents=True)
for digest, contents in texts.items():
    if hashlib.sha256(contents).hexdigest() != digest:
        sys.exit(f"licence text does not match its digest {digest}")
    (target / "texts" / f"{digest}.txt").write_bytes(contents)
inventory = {"schema": 1, "product": "stade", "components": len(entries), "entries": entries}
(target / "index.json").write_text(json.dumps(inventory, ensure_ascii=False, indent=1, sort_keys=True) + "\n")
print(f"{len(entries)} components, {len(texts)} licence texts, {len(crates)} crates in the SDK")
