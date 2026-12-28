"""Combine the installed Debian packages and the inventories in a Community image."""
import hashlib
import json
import re
import sys
from pathlib import Path

TARGETS = ("aarch64-apple-darwin", "aarch64-unknown-linux-musl",
           "x86_64-apple-darwin", "x86_64-unknown-linux-musl")
# Trivy cannot parse these mixed terms. The checksums below pin the full texts.
DEBIAN_TERMS = {
    "libcrypt1": "libxcrypt (LGPL and individual file licenses)",
    "libgcc-s1": "GCC (including the GCC Runtime Library Exception)",
    "libstdc++6": "GCC (including the GCC Runtime Library Exception)",
    "libncurses6": "ncurses (BSD, MIT and X11 terms)",
}


def read_bom(path):
    bom = json.loads(path.read_bytes())
    if bom["bomFormat"] != "CycloneDX" or not bom["components"]:
        raise ValueError(f"Invalid inventory in {path}")
    return bom


def add_debian(root, bom, texts):
    baseline = Path(__file__).with_name("debian-copyright.sha256")
    expected = {path: sha for sha, path in (row.split() for row in baseline.read_text().splitlines())}
    installed = set()
    for stanza in (root / "status").read_text().split("\n\n"):
        fields = dict(re.findall(r"^([A-Za-z-]+): (.*)$", stanza, re.M))
        if fields.get("Status", "").endswith(" ok installed"):
            installed.add((fields["Package"], fields["Version"]))

    found = set()
    for item in bom["components"]:
        if item["type"] == "operating-system":
            continue
        name = item["name"]
        if (name, item["version"]) not in installed:
            raise ValueError(f"Unexpected Debian component {name}")
        found.add((name, item["version"]))
        path = f"{name}/copyright"
        text = (root / "doc" / path).read_bytes()
        if hashlib.sha256(text).hexdigest() != expected.get(path):
            raise ValueError(f"Review the Debian copyright file for {name}")
        if not item.get("licenses"):
            if name not in DEBIAN_TERMS:
                raise ValueError(f"Missing license for {name}")
            item["licenses"] = [{"license": {"name": DEBIAN_TERMS[name]}}]
        texts.append((path, text))
    if not found or found != installed:
        raise ValueError(f"Missing packages in the image inventory: {installed - found}")
    for path in sorted((root / "common").iterdir()):
        if not path.is_symlink():
            texts.append((f"common-licenses/{path.name}", path.read_bytes()))


def main(root, arch, ref):
    bom = read_bom(root / "deb.json")
    image = bom["metadata"]["component"]
    app = root / "app"
    files = ["LICENSE", "NOTICE"]
    groups = ["beam", "browser"]
    if ref != "geared:local":
        image["hashes"] = [{"alg": "SHA-256", "content": ref.split("@sha256:")[1]}]
        files.append("CLI-LICENSE")
        groups.extend(TARGETS)
    texts = [(file, (app / file).read_bytes()) for file in files]
    add_debian(root, bom, texts)
    for group in groups:
        inventory = read_bom(app / f"{group}.cdx.json")
        components = inventory["components"]
        if not all(item.get("licenses") for item in components):
            raise ValueError(f"Missing license in {group}")
        if group == "beam":
            server = inventory["metadata"]["component"]
            server["licenses"] = [{"license": {"name": "FSL-1.1-ALv2"}}]
            bom["components"].append(server)
        if group in TARGETS:
            client = inventory["metadata"]["component"]
            client["components"] = components
            components = [client]
        bom["components"].extend(components)
        file = f"{group}.NOTICES.txt"
        texts.append((file, (app / file).read_bytes()))

    with Path(f"{arch}.NOTICES.txt").open("wb") as out:
        for name, text in texts:
            if not text.strip():
                raise ValueError(f"Empty notice in {name}")
            out.write(f"\n=== {name} ===\n".encode() + text + b"\n")
    Path(f"{arch}.cdx.json").write_text(json.dumps(bom, indent=2) + "\n")


if __name__ == "__main__":
    main(Path(sys.argv[1]), sys.argv[2], sys.argv[3])
