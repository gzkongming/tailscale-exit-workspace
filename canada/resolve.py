#!/usr/bin/env python3
"""Resolve a rebuild's release choices from upstream metadata; never install anything."""
import argparse
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import sys
import time
import urllib.request


def get(url):
    for attempt in range(3):
        try:
            request = urllib.request.Request(url, headers={"User-Agent": "canada-workspace/1"})
            with urllib.request.urlopen(request, timeout=20) as response:
                return response.read()
        except OSError:
            if attempt == 2:
                raise
            time.sleep(attempt + 1)


def json_get(url):
    return json.loads(get(url))


def version(value):
    value = value.removeprefix("v")
    if not re.fullmatch(r"\d+(?:\.\d+){0,2}", value):
        raise ValueError(f"expected a stable version number, got {value!r}")
    return value


def numbers(value):
    return tuple(map(int, version(value).split(".")))


def checksum(data, filename=None):
    for line in data.decode().splitlines():
        fields = line.split()
        if fields and re.fullmatch(r"[a-fA-F0-9]{64}", fields[0]):
            if filename is None or (len(fields) > 1 and fields[-1].lstrip("*") == filename):
                return fields[0].lower()
    raise ValueError(f"no SHA-256 found for {filename or 'download'}")


def release(repo, choice):
    endpoint = "latest" if choice == "latest" else "tags/v" + version(choice)
    result = json_get(f"https://api.github.com/repos/{repo}/releases/{endpoint}")
    if result.get("draft") or result.get("prerelease"):
        raise ValueError(f"{repo}: expected a published stable release")
    return result


def resolve_tailscale(choice="latest"):
    base = "https://pkgs.tailscale.com/stable/"
    ts_version = version(json_get(base + "?mode=json")["TarballsVersion"] if choice == "latest" else choice)
    url = base + f"tailscale_{ts_version}_amd64.tgz"
    return {"version": ts_version, "url": url, "sha256": checksum(get(url + ".sha256"))}


def resolve(tailscale="latest", proot="latest", ubuntu="lts", nvm="latest", node="lts"):
    policy = dict(tailscale=tailscale, proot=proot, ubuntu=ubuntu, nvm=nvm, node=node)
    ts = resolve_tailscale(tailscale)

    pr = release("proot-me/proot", proot)
    asset = next((a for a in pr["assets"] if a["name"] == "proot"), None)
    if not asset:
        raise ValueError("PRoot release has no 'proot' x86_64 binary; adapt the provider before applying")
    digest = asset.get("digest") or ""
    if digest.startswith("sha256:"):
        pr_sha = digest.split(":", 1)[1]
    else:
        sums = next(a for a in pr["assets"] if a["name"] == "SHA256SUMS")
        pr_sha = checksum(get(sums["browser_download_url"]), asset["name"])

    if ubuntu == "lts":
        records = []
        # Use released-series metadata, not the LTS upgrade-promotion schedule.
        for paragraph in get("https://changelogs.ubuntu.com/meta-release").decode().split("\n\n"):
            fields = dict(line.split(": ", 1) for line in paragraph.splitlines() if ": " in line)
            if fields.get("Supported") == "1" and "LTS" in fields.get("Version", ""):
                records.append(fields["Version"].split()[0])
        newest = max(records, key=numbers)
        series = ".".join(newest.split(".")[:2])
    else:
        series = version(ubuntu)
        if not re.fullmatch(r"\d+\.\d+", series):
            raise ValueError("Ubuntu override must name a series (for example YY.MM)")
    base = f"https://cdimage.ubuntu.com/ubuntu-base/releases/{series}/release/"
    sums = get(base + "SHA256SUMS")
    candidates = re.findall(r"ubuntu-base-(\d+\.\d+(?:\.\d+)?)-base-amd64\.tar\.gz", sums.decode())
    candidates = [v for v in candidates if v == series or v.startswith(series + ".")]
    ubuntu_version = max(candidates, key=numbers)
    ubuntu_file = f"ubuntu-base-{ubuntu_version}-base-amd64.tar.gz"

    nv = release("nvm-sh/nvm", nvm)
    nv_version = version(nv["tag_name"])
    nv_url = f"https://raw.githubusercontent.com/nvm-sh/nvm/v{nv_version}/install.sh"
    # nvm publishes no installer checksum: record the HTTPS content's digest for this run.
    nv_sha = hashlib.sha256(get(nv_url)).hexdigest()

    nodes = json_get("https://nodejs.org/dist/index.json")
    if node == "lts":
        nodes = [entry for entry in nodes if entry.get("lts")]
    elif node != "latest":
        wanted = version(node)
        nodes = [entry for entry in nodes if version(entry["version"]) == wanted or
                 version(entry["version"]).startswith(wanted + ".")]
    node_version = max((entry["version"] for entry in nodes), key=numbers)
    node_base = f"https://nodejs.org/dist/{node_version}/"
    node_file = f"node-{node_version}-linux-x64.tar.xz"
    result = {
        "schema": 1,
        "resolved_at": dt.datetime.now(dt.timezone.utc).isoformat(),
        "policy": policy,
        "tailscale": ts,
        "proot": {"version": version(pr["tag_name"]), "url": asset["browser_download_url"], "sha256": pr_sha},
        "ubuntu": {"version": ubuntu_version, "series": series, "image": "ubuntu:" + series,
                   "url": base + ubuntu_file, "sha256": checksum(sums, ubuntu_file)},
        "nvm": {"version": nv_version, "url": nv_url, "sha256": nv_sha,
                "checksum_source": "observed HTTPS content; not an independent publisher signature"},
        "node": {"version": version(node_version), "url": node_base + node_file,
                 "sha256": checksum(get(node_base + "SHASUMS256.txt"), node_file)},
    }
    shell_values(result)  # Validate before persisting or using any selected inputs.
    return result


def component_values(component, prefix, item):
    if not re.fullmatch(r"[a-fA-F0-9]{64}", item["sha256"]):
        raise ValueError(f"invalid {component} SHA-256")
    if not item["url"].startswith("https://") or any(c in item["url"] for c in "\r\n\x00"):
        raise ValueError(f"invalid {component} HTTPS URL")
    return {prefix + "_VERSION": version(item["version"]), prefix + "_URL": item["url"], prefix + "_SHA256": item["sha256"]}


def shell_values(data):
    if data.get("schema") != 1:
        raise ValueError("unsupported resolution record schema")
    result = {}
    for component, prefix in (("tailscale", "TS"), ("proot", "PROOT"), ("ubuntu", "UBUNTU"), ("nvm", "NVM"), ("node", "NODE")):
        result.update(component_values(component, prefix, data[component]))
    result["UBUNTU_BASE"] = data["ubuntu"]["url"].rsplit("/", 1)[1]
    result["UBUNTU_IMAGE"] = "ubuntu:" + version(data["ubuntu"]["series"])
    result["NODE_VERSION"] = version(data["node"]["version"])
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--read", type=Path, help="reuse a previous resolution record instead of querying upstream")
    parser.add_argument("--output", type=Path, help="save choices and checksums for this rebuild")
    parser.add_argument("--format", choices=("json", "shell", "summary"), default="summary")
    parser.add_argument("--tailscale-only", action="store_true",
                        help="resolve only Tailscale and print its shell values (bootstrap.sh tailscale-upgrade)")
    for name, default in (("tailscale", "latest"), ("proot", "latest"), ("ubuntu", "lts"), ("nvm", "latest"), ("node", "lts")):
        env = {"tailscale": "TS_VERSION", "ubuntu": "UBUNTU_SERIES", "node": "NODE_VERSION"}.get(name, name.upper() + "_VERSION")
        parser.add_argument("--" + name, default=os.environ.get(env, default))
    args = parser.parse_args()
    if args.tailscale_only:
        for key, value in component_values("tailscale", "TS", resolve_tailscale(args.tailscale)).items():
            print(key + "=" + shlex.quote(value))
        return
    data = json.loads(args.read.read_text()) if args.read else resolve(**{name: getattr(args, name) for name in ("tailscale", "proot", "ubuntu", "nvm", "node")})
    values = shell_values(data)
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        temp = args.output.with_name(args.output.name + ".tmp")
        temp.write_text(json.dumps(data, indent=2) + "\n")
        temp.replace(args.output)
    if args.format == "json":
        print(json.dumps(data, indent=2))
    elif args.format == "shell":
        for key, value in values.items():
            print(key + "=" + shlex.quote(value))
    else:
        print("Resolved", data["resolved_at"], "(Linux x86_64 adapter)")
        for name in ("tailscale", "proot", "ubuntu", "nvm", "node"):
            print(f"  {name:10} {data[name]['version']}")
        if args.output:
            print("Saved", args.output)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, StopIteration) as error:
        sys.exit(f"Resolution failed: {error}. Inspect upstream metadata or supply a previous record with --read.")
