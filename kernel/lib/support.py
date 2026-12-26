#!/usr/bin/env python3
"""Version, patch, and config helpers for the rem kernel build."""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

CACHY_RELEASES = "https://api.github.com/repos/CachyOS/linux/releases?per_page=40"
TAG_RE = re.compile(r"^cachyos-(\d+\.\d+\.\d+)-(\d+)$")
BORE_VERSION_RE = re.compile(r'SCHED_BORE_VERSION\s+"([^"]+)"')
PIKA_API = "https://git.pika-os.com/api/v1/repos/kernel-packages"

REQUIRED_SYMBOLS = {
    "CONFIG_CACHY": "y",
    "CONFIG_DEBUG_INFO_BTF": "y",
    "CONFIG_DEBUG_INFO_COMPRESSED_ZSTD": "y",
    "CONFIG_SCHED_BORE": "y",
    "CONFIG_SCHED_CLASS_EXT": "y",
    "CONFIG_HZ_1000": "y",
    "CONFIG_PREEMPT": "y",
    "CONFIG_PREEMPT_DYNAMIC": "y",
    "CONFIG_MQ_IOSCHED_ADIOS": "y",
    "CONFIG_MQ_IOSCHED_DEADLINE": "y",
    "CONFIG_IOSCHED_BFQ": "y",
    "CONFIG_TCP_CONG_BBR3": "m",
    "CONFIG_DEFAULT_CUBIC": "y",
    "CONFIG_PCI_ACS_OVERRIDE": "y",
    "CONFIG_CC_OPTIMIZE_FOR_PERFORMANCE": "y",
    "CONFIG_LTO_CLANG_THIN": "y",
    "CONFIG_NTSYNC": "m",
    "CONFIG_WIREGUARD": "m",
    "CONFIG_RUST": "y",
    "CONFIG_ANDROID_BINDER_IPC_RUST": "y",
    "CONFIG_ACPI_CALL": "m",
    "CONFIG_IKCONFIG": "y",
    "CONFIG_SECURITY_LOCKDOWN_LSM": "y",
    "CONFIG_MODULE_SIG": "y",
}

FORBIDDEN_SYMBOLS = {
    "CONFIG_PREEMPT_RT": "y",
    "CONFIG_CC_OPTIMIZE_FOR_PERFORMANCE_O3": "y",
    "CONFIG_AUTOFDO_CLANG": "y",
    "CONFIG_MODULE_SIG_FORCE": "y",
    "CONFIG_SECURITY_LOCKDOWN_LSM_EARLY": "y",
    "CONFIG_MQ_IOSCHED_DEFAULT_ADIOS": "y",
    "CONFIG_LTO_CLANG_THIN_DIST": "y",
}

HANDHELD_SYMBOLS = {
    "CONFIG_AMD_PRIVATE_COLOR": "y",
    "CONFIG_SENSORS_STEAMDECK": "m",
    "CONFIG_MFD_STEAMDECK": "m",
    "CONFIG_SND_SOC_AW87XXX": "m",
    "CONFIG_HID_ASUS_ALLY": "m",
    "CONFIG_HID_LENOVO_GO": "m",
    "CONFIG_HID_LENOVO_GO_S": "m",
    "CONFIG_MSI_WMI_PLATFORM": "m",
    "CONFIG_ZOTAC_ZONE_HID": "m",
    "CONFIG_LEDS_STEAMDECK": "m",
    "CONFIG_LEDS_VALVE": "m",
    "CONFIG_ZOTAC_ZONE_PLATFORM": "m",
    "CONFIG_EXTCON_STEAMDECK": "m",
    "CONFIG_HID_MSI": "m",
}


def run(cmd: list[str], cwd: Path | None = None, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        cwd=cwd,
        check=check,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )


RETRY_STATUS = {429, 500, 502, 503, 504}


def github_headers() -> dict[str, str]:
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "rem-kernel-build",
    }
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return headers


def urlopen_retry(request: urllib.request.Request) -> bytes:
    delay = 2
    last_error: Exception | None = None
    for attempt in range(8):
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                return response.read()
        except urllib.error.HTTPError as exc:
            last_error = exc
            if exc.code not in RETRY_STATUS or attempt == 7:
                raise
        except urllib.error.URLError as exc:
            last_error = exc
            if attempt == 7:
                raise
        time.sleep(delay)
        delay = min(delay * 2, 30)
    raise SystemExit(f"request failed: {request.full_url}: {last_error}")


def github_request(url: str) -> object:
    request = urllib.request.Request(url, headers=github_headers())
    return json.loads(urlopen_retry(request).decode("utf-8"))


def github_file(repo: str, path: str, ref: str) -> str:
    headers = github_headers()
    headers["Accept"] = "application/vnd.github.raw"
    request = urllib.request.Request(
        f"https://api.github.com/repos/{repo}/contents/{path}?ref={ref}",
        headers=headers,
    )
    return urlopen_retry(request).decode("utf-8")


def resolve_tag_commit(repo: str, tag: str) -> str:
    ref = github_request(f"https://api.github.com/repos/{repo}/git/ref/tags/{tag}")
    if not isinstance(ref, dict) or "object" not in ref:
        raise SystemExit(f"{repo} tag {tag} is not available")
    obj = ref["object"]
    if obj.get("type") == "tag":
        annotated = github_request(str(obj["url"]))
        if not isinstance(annotated, dict) or "object" not in annotated:
            raise SystemExit(f"{repo} annotated tag {tag} is not available")
        obj = annotated["object"]
    commit = str(obj.get("sha", ""))
    if obj.get("type") != "commit" or not commit:
        raise SystemExit(f"{repo} tag {tag} does not point at a commit")
    return commit


def pkgbuild_srcname(text: str) -> str:
    values: dict[str, str] = {}
    for key in ("_major", "_minor", "_tagrel"):
        match = re.search(rf"^{key}=(\S+)$", text, re.MULTILINE)
        if not match:
            raise SystemExit(f"linux-cachyos PKGBUILD is missing {key}")
        values[key] = match.group(1).strip().strip("'\"")
    return f"cachyos-{values['_major']}.{values['_minor']}-{values['_tagrel']}"


def packaging_commit_for_tag(tag: str) -> tuple[str, str]:
    for page in range(1, 6):
        commits = github_request(
            "https://api.github.com/repos/CachyOS/linux-cachyos/commits"
            f"?sha=master&per_page=100&page={page}"
        )
        if not isinstance(commits, list) or not commits:
            break
        for commit in commits:
            sha = str(commit.get("sha", ""))
            date = str(commit.get("commit", {}).get("committer", {}).get("date", ""))
            if not sha or not date:
                continue
            pkgbuild = github_file(
                "CachyOS/linux-cachyos",
                "linux-cachyos/PKGBUILD",
                sha,
            )
            if pkgbuild_srcname(pkgbuild) == tag:
                return sha, date
    raise SystemExit(f"no linux-cachyos commit packages {tag}")


def bore_version(text: str) -> str:
    match = BORE_VERSION_RE.search(text)
    if not match:
        raise SystemExit("BORE patch has no SCHED_BORE_VERSION")
    return match.group(1)


def version_key(version: str) -> tuple[int, ...]:
    parts = version.split(".")
    if not parts or any(not part.isdigit() for part in parts):
        raise SystemExit(f"BORE version is not numeric: {version}")
    return tuple(int(part) for part in parts)


def pika_json(url: str) -> object | None:
    request = urllib.request.Request(
        url,
        headers={"Accept": "application/json", "User-Agent": "rem-kernel-build"},
    )
    try:
        return json.loads(urlopen_retry(request).decode("utf-8"))
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            return None
        raise SystemExit(f"PikaOS request failed: {url}") from exc


def pika_bore(series: str) -> dict[str, str] | None:
    repo = f"linux-pikaos-{series}"
    commits = pika_json(f"{PIKA_API}/{repo}/commits?sha=main&limit=1")
    if commits is None:
        return None
    if not isinstance(commits, list) or not commits:
        raise SystemExit(f"PikaOS {repo} has no commit on main")
    commit = str(commits[0].get("sha", ""))
    if not commit:
        raise SystemExit(f"PikaOS {repo} commit is missing")
    payload = pika_json(
        f"{PIKA_API}/{repo}/contents/patches/0002-bore.patch?ref={commit}"
    )
    if not isinstance(payload, dict) or payload.get("encoding") != "base64":
        raise SystemExit(f"PikaOS {repo} BORE patch is not available")
    text = base64.b64decode(str(payload.get("content", ""))).decode("utf-8")
    if not text.strip():
        raise SystemExit(f"PikaOS {repo} BORE patch is empty")
    return {"commit": commit, "version": bore_version(text), "text": text}


def select_bore(series: str, cachy_patch: Path, tree: Path, output: Path) -> dict[str, str]:
    cachy_text = cachy_patch.read_text(encoding="utf-8")
    cachy_version = bore_version(cachy_text)
    chosen_source = "cachyos"
    chosen_version = cachy_version
    chosen_text = cachy_text
    pika_version = ""
    pika_commit = ""
    pika = pika_bore(series)
    if pika is not None:
        pika_version = pika["version"]
        pika_commit = pika["commit"]
        if version_key(pika_version) > version_key(cachy_version):
            candidate = output.with_suffix(".pika")
            candidate.write_text(pika["text"], encoding="utf-8")
            if not git_apply(tree, candidate, check_only=True):
                candidate.unlink(missing_ok=True)
                raise SystemExit(
                    f"PikaOS BORE {pika_version} is newer than CachyOS BORE {cachy_version} "
                    "but does not apply to this tree"
                )
            candidate.unlink(missing_ok=True)
            chosen_source = "pikaos"
            chosen_version = pika_version
            chosen_text = pika["text"]
    output.write_text(chosen_text, encoding="utf-8")
    return {
        "source": chosen_source,
        "version": chosen_version,
        "cachyos_version": cachy_version,
        "pikaos_version": pika_version,
        "pikaos_commit": pika_commit,
        "patch": output.name,
    }


def patches_commit_at(until: str) -> str:
    commits = github_request(
        "https://api.github.com/repos/cachyos/kernel-patches/commits"
        f"?sha=master&until={until}&per_page=1"
    )
    if not isinstance(commits, list) or not commits:
        raise SystemExit(f"no kernel-patches commit at or before {until}")
    sha = str(commits[0].get("sha", ""))
    if not sha:
        raise SystemExit(f"no kernel-patches commit at or before {until}")
    return sha


def latest_cachyos() -> dict[str, str]:
    releases = github_request(CACHY_RELEASES)
    if not isinstance(releases, list):
        raise SystemExit("CachyOS release list is not available")
    chosen = None
    for release in releases:
        tag = str(release.get("tag_name", ""))
        match = TAG_RE.match(tag)
        if not match:
            continue
        version, tagrel = match.group(1), match.group(2)
        key = tuple(int(part) for part in version.split(".")) + (int(tagrel),)
        if chosen is None or key > chosen[0]:
            chosen = (key, tag, version, tagrel, release)
    if chosen is None:
        raise SystemExit("no stable CachyOS linux release found")
    _, tag, version, tagrel, release = chosen
    assets = {asset["name"]: asset["browser_download_url"] for asset in release.get("assets", [])}
    tarball = f"{tag}.tar.gz"
    signature = f"{tag}.tar.gz.asc"
    if tarball not in assets or signature not in assets:
        raise SystemExit(f"CachyOS release {tag} is missing the signed tarball")
    published = str(release.get("published_at", ""))
    if not published:
        raise SystemExit(f"CachyOS release {tag} has no publication time")
    cachyos_commit = resolve_tag_commit("CachyOS/linux", tag)
    config_commit, config_date = packaging_commit_for_tag(tag)
    patches_commit = patches_commit_at(config_date)
    series = ".".join(version.split(".")[:2])
    return {
        "tag": tag,
        "version": version,
        "tagrel": tagrel,
        "series": series,
        "package_version": f"{version}-{tagrel}",
        "published_at": published,
        "cachyos_commit": cachyos_commit,
        "linux_cachyos_commit": config_commit,
        "linux_cachyos_commit_date": config_date,
        "kernel_patches_commit": patches_commit,
        "config_url": (
            "https://api.github.com/repos/CachyOS/linux-cachyos/contents/"
            f"linux-cachyos/config?ref={config_commit}"
        ),
        "patches_base_url": (
            "https://api.github.com/repos/cachyos/kernel-patches/contents/"
            f"{series}"
        ),
        "patches_ref": patches_commit,
        "tarball_url": assets[tarball],
        "signature_url": assets[signature],
        "tarball_name": tarball,
        "signature_name": signature,
    }


def git_apply(tree: Path, patch: Path, reverse: bool = False, check_only: bool = False) -> bool:
    cmd = ["git", "apply", "--whitespace=nowarn"]
    if reverse:
        cmd.append("--reverse")
    if check_only:
        cmd.append("--check")
    cmd.append(str(patch))
    result = run(cmd, cwd=tree, check=False)
    return result.returncode == 0


def patch_files(patch: Path) -> list[str]:
    files: list[str] = []
    for line in patch.read_text(errors="replace").splitlines():
        if line.startswith("+++ b/"):
            name = line[6:].strip()
            if name != "/dev/null":
                files.append(name)
    return files


def added_lines(patch: Path) -> list[str]:
    lines: list[str] = []
    for line in patch.read_text(errors="replace").splitlines():
        if line.startswith("+") and not line.startswith("+++"):
            text = line[1:].strip()
            if len(text) >= 12 and not text.startswith(("/*", "*", "//", "#")):
                lines.append(text)
    return lines


def patch_already_present(tree: Path, patch: Path) -> bool:
    wanted = added_lines(patch)
    if len(wanted) < 3:
        return False
    corpus = []
    for name in patch_files(patch):
        path = tree / name
        if path.is_file():
            corpus.append(path.read_text(errors="replace"))
    if not corpus:
        return False
    blob = "\n".join(corpus)
    hits = sum(1 for line in wanted if line in blob)
    return hits / len(wanted) >= 0.9


def list_patches(directory: Path) -> list[Path]:
    if not directory.is_dir():
        return []
    return sorted(
        path
        for path in directory.iterdir()
        if path.is_file() and path.suffix == ".patch" and not path.name.endswith(".patch.disabled")
    )


def apply_patches(tree: Path, patch_dir: Path) -> list[dict]:
    report: list[dict] = []
    for patch in list_patches(patch_dir):
        entry = {"patch": patch.name, "files": patch_files(patch)}
        if git_apply(tree, patch, reverse=True, check_only=True):
            entry["action"] = "skip-already-applied"
            report.append(entry)
            continue
        if patch_already_present(tree, patch):
            entry["action"] = "skip-already-in-kernel"
            report.append(entry)
            continue
        if git_apply(tree, patch, check_only=True):
            applied = run(["git", "apply", "--whitespace=nowarn", str(patch)], cwd=tree, check=False)
            if applied.returncode != 0:
                raise SystemExit(f"required patch failed while applying: {patch.name}\n{applied.stderr}")
            entry["action"] = "applied"
            report.append(entry)
            continue
        raise SystemExit(f"required patch does not apply: {patch.name}")
    return report


def parse_config(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    for line in path.read_text(errors="replace").splitlines():
        if line.startswith("CONFIG_") and "=" in line:
            key, value = line.split("=", 1)
            values[key] = value
        elif line.startswith("# CONFIG_") and line.endswith(" is not set"):
            values[line[2:-11]] = "n"
    return values


def merge_fragment(base: Path, fragment: Path, output: Path) -> dict:
    values = parse_config(base)
    applied = []
    for raw in fragment.read_text().splitlines():
        line = raw.strip()
        if line.startswith("# CONFIG_") and line.endswith(" is not set"):
            symbol = line[2:-11]
            values[symbol] = "n"
            applied.append(symbol)
            continue
        if line.startswith("CONFIG_") and "=" in line:
            key, value = line.split("=", 1)
            values[key] = value
            applied.append(key)
    lines = []
    for key, value in values.items():
        if value == "n":
            lines.append(f"# {key} is not set")
        else:
            lines.append(f"{key}={value}")
    output.write_text("\n".join(lines) + "\n")
    return {"applied": applied, "output": str(output)}


def symbol_matches(actual: str, expected: str) -> bool:
    if expected == "y":
        return actual == "y"
    if expected == "m":
        return actual in {"y", "m"}
    return actual == expected


def verify_config(config_path: Path, isa: str) -> None:
    values = parse_config(config_path)
    missing = []
    required = dict(REQUIRED_SYMBOLS)
    for symbol, expected in required.items():
        actual = values.get(symbol, "n")
        if not symbol_matches(actual, expected):
            missing.append(f"{symbol} expected {expected}, got {actual}")
    for symbol, forbidden in FORBIDDEN_SYMBOLS.items():
        if values.get(symbol, "n") == forbidden:
            missing.append(f"{symbol} must stay off")
    for symbol in HANDHELD_SYMBOLS:
        if symbol in {"CONFIG_HID_LENOVO_GO", "CONFIG_HID_LENOVO_GO_S", "CONFIG_MSI_WMI_PLATFORM", "CONFIG_HID_MSI"}:
            continue
        if values.get(symbol, "n") in {"y", "m"}:
            missing.append(f"{symbol} must stay off the rem kernel")
    version = values.get("CONFIG_X86_64_VERSION", "")
    if isa == "v2" and version not in {"2", ""}:
        missing.append(f"CONFIG_X86_64_VERSION expected 2, got {version or 'unset'}")
    if isa == "v3" and version not in {"3", ""}:
        missing.append(f"CONFIG_X86_64_VERSION expected 3, got {version or 'unset'}")
    if missing:
        raise SystemExit("kernel config does not match the rem recipe:\n" + "\n".join(missing))


def published_versions(packages_path: Path) -> dict[str, str]:
    found: dict[str, str] = {}
    current = None
    if not packages_path.is_file():
        return found
    for line in packages_path.read_text(errors="replace").splitlines():
        if line.startswith("Package: "):
            current = line.split(":", 1)[1].strip()
        elif current and line.startswith("Version: "):
            found[current] = line.split(":", 1)[1].strip()
            current = None
    return found


def main() -> None:
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="cmd", required=True)

    sub.add_parser("latest")

    apply_cmd = sub.add_parser("apply")
    apply_cmd.add_argument("--tree", required=True)
    apply_cmd.add_argument("--patches", required=True)
    apply_cmd.add_argument("--report", required=True)

    merge = sub.add_parser("merge-config")
    merge.add_argument("--base", required=True)
    merge.add_argument("--fragment", required=True)
    merge.add_argument("--output", required=True)

    verify = sub.add_parser("verify-config")
    verify.add_argument("--config", required=True)
    verify.add_argument("--isa", required=True, choices=("v2", "v3"))

    published = sub.add_parser("published")
    published.add_argument("--packages", required=True)

    bore = sub.add_parser("select-bore")
    bore.add_argument("--series", required=True)
    bore.add_argument("--cachy-patch", required=True)
    bore.add_argument("--tree", required=True)
    bore.add_argument("--output", required=True)
    bore.add_argument("--report", required=True)

    args = parser.parse_args()
    if args.cmd == "latest":
        print(json.dumps(latest_cachyos(), indent=2))
        return
    if args.cmd == "apply":
        report = apply_patches(Path(args.tree), Path(args.patches))
        Path(args.report).write_text(json.dumps(report, indent=2) + "\n")
        print(f"patches recorded {len(report)}")
        return
    if args.cmd == "merge-config":
        data = merge_fragment(Path(args.base), Path(args.fragment), Path(args.output))
        print(f"merged {len(data['applied'])} rem symbols")
        return
    if args.cmd == "verify-config":
        verify_config(Path(args.config), args.isa)
        print("rem kernel config checks passed")
        return
    if args.cmd == "published":
        print(json.dumps(published_versions(Path(args.packages)), indent=2))
        return
    if args.cmd == "select-bore":
        report = select_bore(
            args.series,
            Path(args.cachy_patch),
            Path(args.tree),
            Path(args.output),
        )
        Path(args.report).write_text(json.dumps(report, indent=2) + "\n")
        print(f"BORE {report['version']} from {report['source']}")
        return
    raise SystemExit(f"unknown command {args.cmd}")


if __name__ == "__main__":
    try:
        main()
    except BrokenPipeError:
        sys.exit(0)
