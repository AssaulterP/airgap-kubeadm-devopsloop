#!/usr/bin/env python3
"""Choose the host RPMs for an air-gapped kubeadm node.

Used for HCL DevOps Loop (single-node or multi-node). The workloads that
need a host package are kubeadm, the NFS subdir provisioner, and the
container runtime. Emissary and cert-manager run inside the cluster.

Reads rhel-10-rpms, rpm-repo, and rpm-repo-excluded. Prints one RPM path
per line on stdout. Progress goes to stderr.

A package that is already installed is left alone. It is upgraded only when
something being installed requires a newer build. A folder build older than
the installed package is never chosen. When an upgrade would remove a
capability that another installed package still requires, that package is
upgraded from the folder in the same set (for example python3-libselinux
when libselinux moves from 3.8 to 3.11).

golang, gcc, git, and kernel packages are never selected. kubeadm 1.36
from rpm-repo is preferred over kubeadm 1.32 in rhel-10-rpms. nfs-utils
2.8.3-9 is preferred over the older 2.8.3-5 copy, because it requires
libnfsidmap 1:2.8.3-9 exactly. A host that already has sssd-common 2.10
requires sssd-nfs-idmap 2.10.2-3 once libnfsidmap is installed. That exact
build is used. The 2.12 copy in rpm-repo-excluded does not satisfy it.
"""

from __future__ import annotations

import argparse
import os
import re
import struct
import subprocess
import sys
from collections import Counter, defaultdict

SENSE_LESS = 2
SENSE_GREATER = 4
SENSE_EQUAL = 8
RPMLIB_SENSE = 1 << 24

BLOCK = {
    "gcc",
    "gcc-c++",
    "git",
    "git-core",
    "golang",
    "golang-bin",
    "golang-src",
    "kernel",
    "kernel-core",
    "kernel-headers",
    "kernel-modules",
    "kernel-modules-core",
}

ROOTS = [
    "kubeadm",
    "kubelet",
    "kubectl",
    "kubernetes-cni",
    "cri-tools",
    "containerd.io",
    "container-selinux",
    "iptables-nft",
    "nftables",
    "conntrack-tools",
    "socat",
    "nfs-utils",
    "rpcbind",
    "haproxy",
    "nmap",
    "nmap-ncat",
    "docker-ce",
    "docker-ce-cli",
    "docker-ce-rootless-extras",
    "docker-buildx-plugin",
    "docker-compose-plugin",
]


def rpmvercmp(a: str, b: str) -> int:
    if a == b:
        return 0
    i = j = 0
    la, lb = len(a), len(b)
    while i < la or j < lb:
        while i < la and not a[i].isalnum() and a[i] not in "~^":
            i += 1
        while j < lb and not b[j].isalnum() and b[j] not in "~^":
            j += 1
        a_tilde = i < la and a[i] == "~"
        b_tilde = j < lb and b[j] == "~"
        if a_tilde or b_tilde:
            if not a_tilde:
                return 1
            if not b_tilde:
                return -1
            i += 1
            j += 1
            continue
        a_caret = i < la and a[i] == "^"
        b_caret = j < lb and b[j] == "^"
        if a_caret or b_caret:
            if not a_caret:
                return -1
            if not b_caret:
                return 1
            i += 1
            j += 1
            continue
        if i >= la and j >= lb:
            return 0
        if i >= la:
            return -1
        if j >= lb:
            return 1
        if a[i].isdigit() != b[j].isdigit():
            return 1 if a[i].isdigit() else -1
        i1, j1 = i, j
        if a[i].isdigit():
            while i < la and a[i].isdigit():
                i += 1
            while j < lb and b[j].isdigit():
                j += 1
            sa = a[i1:i].lstrip("0")
            sb = b[j1:j].lstrip("0")
            if len(sa) != len(sb):
                return 1 if len(sa) > len(sb) else -1
            if sa != sb:
                return 1 if sa > sb else -1
        else:
            while i < la and a[i].isalpha():
                i += 1
            while j < lb and b[j].isalpha():
                j += 1
            sa, sb = a[i1:i], b[j1:j]
            if sa != sb:
                return 1 if sa > sb else -1
    return 0


def parse_evr(text: str) -> tuple[int, str, str]:
    epoch = 0
    body = text.strip()
    if not body:
        return 0, "", ""
    if ":" in body:
        raw, body = body.split(":", 1)
        try:
            epoch = int(raw)
        except ValueError:
            body = text.strip()
            epoch = 0
    if "-" in body:
        version, release = body.rsplit("-", 1)
    else:
        version, release = body, ""
    return epoch, version, release


def cmp_evr(left: tuple[int, str, str], right: tuple[int, str, str]) -> int:
    if left[0] != right[0]:
        return -1 if left[0] < right[0] else 1
    compared = rpmvercmp(left[1], right[1])
    if compared:
        return compared
    return rpmvercmp(left[2], right[2])


def evr_text(epoch: int, version: str, release: str) -> str:
    body = version if not release else f"{version}-{release}"
    if epoch:
        return f"{epoch}:{body}"
    return body


def relation(have: str, op: str, need: str) -> bool:
    compared = cmp_evr(parse_evr(have), parse_evr(need))
    if op in ("=", "=="):
        return compared == 0
    if op == ">=":
        return compared >= 0
    if op == "<=":
        return compared <= 0
    if op == ">":
        return compared > 0
    if op == "<":
        return compared < 0
    return False


def sense_op(flags: int) -> str:
    sense = flags & 15
    return {
        0: "",
        SENSE_EQUAL: "=",
        SENSE_GREATER | SENSE_EQUAL: ">=",
        SENSE_LESS | SENSE_EQUAL: "<=",
        SENSE_GREATER: ">",
        SENSE_LESS: "<",
    }.get(sense, "")


def parse_cap(text: str) -> tuple[str, str, str]:
    match = re.match(r"^(\S+)\s+(<=|>=|<|>|=|==)\s+(\S+)$", text.strip())
    if not match:
        return text.strip(), "", ""
    return match.group(1), match.group(2), match.group(3)


def nevra_name(nevra: str) -> str:
    body = nevra.strip().strip(",")
    for arch in (".x86_64", ".noarch", ".i686", ".aarch64", ".ppc64le", ".s390x"):
        if body.endswith(arch):
            body = body[: -len(arch)]
            break
    if body.count("-") < 2:
        return body
    name_ver, _release = body.rsplit("-", 1)
    name, _version = name_ver.rsplit("-", 1)
    return name


class Build:
    def __init__(self, name, epoch, version, release, arch, path):
        self.name = name
        self.epoch = epoch
        self.version = version
        self.release = release
        self.arch = arch
        self.path = path
        self.provides: list[tuple[str, str, str]] = []
        self.requires: list[str] = []
        # True when self.provides is the full RPM provide list, not only the package name.
        self.full_provides = False

    @property
    def evr(self) -> tuple[int, str, str]:
        return self.epoch, self.version, self.release

    @property
    def label(self) -> str:
        return f"{self.epoch}:{self.version}-{self.release}"


def _strings(store: bytes, offset: int, count: int) -> list[str]:
    out = []
    pos = offset
    for _ in range(count):
        end = store.index(b"\x00", pos)
        out.append(store[pos:end].decode("utf-8", "replace"))
        pos = end + 1
    return out


def _ints(store: bytes, offset: int, count: int) -> list[int]:
    return list(struct.unpack(f">{count}i", store[offset : offset + 4 * count]))


def _header(buf: bytes, offset: int):
    if buf[offset : offset + 3] != b"\x8e\xad\xe8":
        raise ValueError("not an RPM header")
    index_count, data_len = struct.unpack(">II", buf[offset + 8 : offset + 16])
    index = offset + 16
    store_at = index + index_count * 16
    entries = []
    for i in range(index_count):
        tag, typ, rel, count = struct.unpack(">IIII", buf[index + i * 16 : index + (i + 1) * 16])
        entries.append((tag, typ, rel, count))
    store = buf[store_at : store_at + data_len]
    end = (store_at + data_len + 7) & ~7
    return entries, store, end


def read_rpm(path: str) -> Build:
    data = open(path, "rb").read()
    _entries, _store, offset = _header(data, 96)
    entries, store, _end = _header(data, offset)
    fields: dict[int, object] = {}
    for tag, typ, rel, count in entries:
        if typ == 6:
            fields[tag] = _strings(store, rel, 1)[0]
        elif typ in (8, 9):
            fields[tag] = _strings(store, rel, count)
        elif typ == 4:
            fields[tag] = _ints(store, rel, count)
    epoch_raw = fields.get(1003)
    epoch = int(epoch_raw[0]) if isinstance(epoch_raw, list) and epoch_raw else 0
    if epoch < 0:
        epoch = 0
    build = Build(
        str(fields.get(1000, "")),
        epoch,
        str(fields.get(1001, "")),
        str(fields.get(1002, "")),
        str(fields.get(1022, "")),
        path,
    )
    names = fields.get(1047) or []
    versions = fields.get(1113) or []
    flags = fields.get(1112) or []
    if isinstance(names, list):
        for name, version, flag in zip(names, versions, flags):
            if str(name).startswith("rpmlib("):
                continue
            op = sense_op(int(flag))
            evr = str(version) if op else ""
            build.provides.append((str(name), op, evr))
    build.full_provides = True
    req_names = fields.get(1049) or []
    req_versions = fields.get(1050) or []
    req_flags = fields.get(1048) or []
    if isinstance(req_names, list):
        for name, version, flag in zip(req_names, req_versions, req_flags):
            if str(name).startswith("rpmlib(") or int(flag) & RPMLIB_SENSE:
                continue
            if str(name).startswith("("):
                build.requires.append(str(name))
                continue
            op = sense_op(int(flag))
            if op:
                build.requires.append(f"{name} {op} {version}")
            else:
                build.requires.append(str(name))
    return build


def load_folder(rpm_dirs, extra: list[str], arch: str) -> dict[str, list[Build]]:
    folder: dict[str, list[Build]] = defaultdict(list)
    paths = []
    if isinstance(rpm_dirs, str):
        rpm_dirs = [rpm_dirs]
    for rpm_dir in rpm_dirs or []:
        if not rpm_dir:
            continue
        for name in sorted(os.listdir(rpm_dir)):
            if name.endswith(".rpm"):
                paths.append(os.path.join(rpm_dir, name))
    paths.extend(extra)
    skipped = 0
    for path in paths:
        build = read_rpm(path)
        if build.arch not in (arch, "noarch"):
            skipped += 1
            continue
        folder[build.name].append(build)
    sys.stderr.write(
        f"==> indexed {len(folder)} package names; skipped {skipped} other-architecture RPMs\n"
    )
    return folder


def parse_provide_line(line: str):
    text = line.strip()
    if not text or text.startswith("rpmlib(") or text.startswith("no package"):
        return None
    return parse_cap(text)


def rpm_query_provides(name: str) -> list[tuple[str, str, str]]:
    try:
        out = subprocess.check_output(["rpm", "-q", "--provides", name], text=True, stderr=subprocess.DEVNULL)
    except (subprocess.CalledProcessError, FileNotFoundError):
        return []
    caps = []
    for line in out.splitlines():
        parsed = parse_provide_line(line)
        if parsed:
            caps.append(parsed)
    return caps


def load_system_provides() -> Counter:
    try:
        out = subprocess.check_output(["rpm", "-qa", "--provides"], text=True, stderr=subprocess.DEVNULL)
    except (subprocess.CalledProcessError, FileNotFoundError):
        return Counter()
    caps: Counter = Counter()
    for line in out.splitlines():
        parsed = parse_provide_line(line)
        if parsed:
            caps[parsed] += 1
    return caps


def rpm_whatrequires(cap: str) -> list[str]:
    try:
        proc = subprocess.run(["rpm", "-q", "--whatrequires", cap], text=True, capture_output=True)
    except FileNotFoundError:
        return []
    if proc.returncode != 0:
        return []
    names = []
    for line in proc.stdout.splitlines():
        line = line.strip()
        if not line or line.startswith("no package"):
            continue
        names.append(nevra_name(line.split()[0]))
    return names


def load_installed_rpm() -> dict[str, Build]:
    out = subprocess.check_output(
        ["rpm", "-qa", "--queryformat", "%{NAME}\t%{EPOCHNUM}\t%{VERSION}\t%{RELEASE}\t%{ARCH}\n"],
        text=True,
        stderr=subprocess.DEVNULL,
    )
    installed: dict[str, Build] = {}
    for line in out.splitlines():
        if not line.strip():
            continue
        name, epoch, version, release, arch = line.split("\t")
        build = Build(name, int(epoch), version, release, arch, "")
        evr = evr_text(build.epoch, build.version, build.release)
        build.provides.append((build.name, "=", evr))
        build.provides.append((f"{build.name}({build.arch})", "=", evr))
        installed[name] = build
    return installed


def cmp_key(build: Build):
    # Sort key that matches RPM epoch/version/release ordering.
    return (build.epoch, _Ver(build.version), _Ver(build.release))


class _Ver:
    def __init__(self, text: str):
        self.text = text

    def __lt__(self, other: "_Ver") -> bool:
        return rpmvercmp(self.text, other.text) < 0

    def __eq__(self, other: object) -> bool:
        return isinstance(other, _Ver) and rpmvercmp(self.text, other.text) == 0

    def __le__(self, other: "_Ver") -> bool:
        return self == other or self < other


def _strip_outer(text: str) -> str:
    body = text.strip()
    if not (body.startswith("(") and body.endswith(")")):
        return body
    depth = 0
    for index, char in enumerate(body):
        if char == "(":
            depth += 1
        elif char == ")":
            depth -= 1
            if depth == 0 and index != len(body) - 1:
                return body
    return body[1:-1].strip() if depth == 0 else body


def _split_top(text: str, keyword: str):
    depth = 0
    index = 0
    while index < len(text):
        char = text[index]
        if char == "(":
            depth += 1
        elif char == ")":
            depth -= 1
        elif depth == 0 and text.startswith(keyword, index):
            return text[:index].strip(), text[index + len(keyword) :].strip()
        index += 1
    return None


class Solver:
    def __init__(self, folder, installed, file_exists, system_caps=None):
        self.folder = folder
        self.installed = installed
        self.file_exists = file_exists
        self.selected: dict[str, Build] = {}
        self.why: dict[str, str] = {}
        self.kept: set[str] = set()
        self.unresolved: list[str] = []
        self.broken: set[str] = set()
        self._dropped_caps: dict[str, list] = {}
        if system_caps is None:
            self.system_caps: Counter = Counter()
            for build in installed.values():
                for cap in build.provides:
                    self.system_caps[cap] += 1
        else:
            self.system_caps = system_caps

    def newer_than_installed(self, build: Build) -> bool:
        current = self.installed.get(build.name)
        if current is None:
            return True
        return cmp_evr(build.evr, current.evr) > 0

    def is_downgrade(self, build: Build) -> bool:
        current = self.installed.get(build.name)
        return current is not None and cmp_evr(build.evr, current.evr) < 0

    def select(self, build: Build, why: str) -> bool:
        if build.name in BLOCK:
            self.unresolved.append(f"{build.name} ({why})")
            return False
        if self.is_downgrade(build):
            self.kept.add(build.name)
            return False
        if self._blocked_base_upgrade(build):
            return False
        current = self.selected.get(build.name)
        if current is build or (current and current.path == build.path):
            return False
        inst = self.installed.get(build.name)
        if inst is not None and cmp_evr(build.evr, inst.evr) != 0:
            self._drop_installed(build.name)
        self.selected[build.name] = build
        self.why[build.name] = why
        return True

    def index(self):
        found: dict[str, list[tuple[str, str]]] = defaultdict(list)
        for (cap, op, evr), count in self.system_caps.items():
            if count > 0:
                found[cap].append((op, evr))
        for build in self.selected.values():
            for cap, op, evr in build.provides:
                found[cap].append((op, evr))
        return found

    def _blocked_base_upgrade(self, build: Build) -> bool:
        # systemd-udev is not in the folder. Upgrading systemd makes dnf try
        # to remove that protected package.
        if build.name not in {"systemd", "systemd-libs", "systemd-pam"}:
            return False
        if build.name not in self.installed or "systemd-udev" not in self.installed:
            return False
        if "systemd-udev" in self.folder:
            return False
        self.kept.add(build.name)
        return True

    def _drop_installed(self, name: str) -> None:
        inst = self.installed.get(name)
        if inst is None or getattr(inst, "_caps_dropped", False):
            return
        inst._caps_dropped = True
        caps = list(inst.provides) if inst.full_provides else rpm_query_provides(name)
        if not caps:
            caps = list(inst.provides)
        self._dropped_caps[name] = caps
        for cap in caps:
            if self.system_caps[cap] > 0:
                self.system_caps[cap] -= 1

    def cap_met(self, idx, name: str, op: str, evr: str) -> bool:
        provides = idx.get(name)
        if not provides:
            return False
        if not op:
            return True
        for pop, pevr in provides:
            if not pop:
                return True
            if pop in ("=", "==") and relation(pevr, op, evr):
                return True
            if pop == op and relation(pevr, op, evr):
                return True
        return False

    def raw_met(self, raw: str, idx) -> bool:
        text = raw.strip()
        if not text or text.startswith("rpmlib("):
            return True
        if text.startswith("/"):
            path = text.split()[0]
            if self.file_exists(path) or self.cap_met(idx, path, "", ""):
                return True
            return False
        if text.startswith("("):
            return self.rich_met(text, idx)
        name, op, evr = parse_cap(text)
        return self.cap_met(idx, name, op, evr)

    def rich_met(self, expr: str, idx) -> bool:
        body = _strip_outer(expr)
        for keyword, kind in (
            (" if ", "if"),
            (" unless ", "unless"),
            (" or ", "or"),
            (" and ", "and"),
            (" with ", "with"),
        ):
            parts = _split_top(body, keyword)
            if parts is None:
                continue
            left, right = parts
            if kind == "if":
                return True if not self.raw_met(right, idx) else self.raw_met(left, idx)
            if kind == "unless":
                return True if self.raw_met(right, idx) else self.raw_met(left, idx)
            if kind == "or":
                return self.raw_met(left, idx) or self.raw_met(right, idx)
            return self.raw_met(left, idx) and self.raw_met(right, idx)
        return self.raw_met(body, idx)

    def candidates(self, name: str, op: str, evr: str) -> list[Build]:
        found = []
        for builds in self.folder.values():
            for build in builds:
                if self.is_downgrade(build) or build.name in BLOCK:
                    continue
                for cap, pop, pevr in build.provides:
                    if cap != name:
                        continue
                    if not op:
                        found.append(build)
                        break
                    if not pop or (pop in ("=", "==") and relation(pevr, op, evr)) or (pop == op and relation(pevr, op, evr)):
                        found.append(build)
                        break
        return found

    def ensure_cap(self, raw: str) -> None:
        name, op, evr = parse_cap(raw.strip())
        if not name:
            return
        idx = self.index()
        if self.cap_met(idx, name, op, evr):
            return
        found = self.candidates(name, op, evr)
        if not found:
            if raw not in self.unresolved:
                self.unresolved.append(raw)
            return
        current_ok = [item for item in found if self.selected.get(item.name) is item or (
            self.selected.get(item.name) and self.selected[item.name].path == item.path
        )]
        if current_ok:
            return
        named = [item for item in found if item.name == name]
        pool = named or found
        # If this name is already selected, replace that build only when it
        # does not satisfy the capability. Otherwise keep the current file
        # so libnfsidmap 2.8.2 is not swapped for 2.8.3.
        chosen = None
        for item in pool:
            current = self.selected.get(item.name)
            if current is not None and current not in found:
                chosen = max((candidate for candidate in pool if candidate.name == item.name), key=cmp_key, default=None)
                break
        if chosen is None:
            chosen = max(pool, key=cmp_key)
        action = "upgrade" if item_installed(self.installed, chosen) else "install"
        self.select(chosen, f"{action} for {raw}")

    def satisfy(self, raw: str) -> None:
        idx = self.index()
        if self.raw_met(raw, idx):
            return
        text = raw.strip()
        if text.startswith("("):
            self.satisfy_rich(text)
            return
        if text.startswith("/"):
            path = text.split()[0]
            if not self.file_exists(path):
                self.ensure_cap(path)
            return
        self.ensure_cap(text)

    def satisfy_rich(self, expr: str) -> None:
        body = _strip_outer(expr)
        idx = self.index()
        for keyword, kind in (
            (" if ", "if"),
            (" unless ", "unless"),
            (" or ", "or"),
            (" and ", "and"),
            (" with ", "with"),
        ):
            parts = _split_top(body, keyword)
            if parts is None:
                continue
            left, right = parts
            if kind == "if":
                if self.raw_met(right, idx):
                    self.satisfy(left)
                return
            if kind == "unless":
                if not self.raw_met(right, idx):
                    self.satisfy(left)
                return
            if kind == "or":
                if self.raw_met(left, idx) or self.raw_met(right, idx):
                    return
                self.satisfy(left)
                if not self.raw_met(left, self.index()):
                    self.satisfy(right)
                return
            self.satisfy(left)
            self.satisfy(right)
            return
        self.satisfy(body)

    def add_root(self, name: str) -> None:
        builds = [item for item in self.folder.get(name, []) if not self.is_downgrade(item)]
        if name in self.installed:
            return
        if not builds:
            raise SystemExit(f"no rpm for required package {name}")
        chosen = max(builds, key=cmp_key)
        self.select(chosen, "required")

    def force_upgrade(self, name: str, why: str) -> bool:
        if name in BLOCK:
            sys.stderr.write(f"==> leaving {name} as it is ({why})\n")
            return False
        builds = [item for item in self.folder.get(name, []) if not self.is_downgrade(item)]
        current = self.installed.get(name)
        if current is not None:
            builds = [item for item in builds if cmp_evr(item.evr, current.evr) > 0]
        if not builds:
            return False
        return self.select(max(builds, key=cmp_key), why)

    def replaced_caps(self) -> set[str]:
        names: set[str] = set()
        for name, build in self.selected.items():
            current = self.installed.get(name)
            if current is None or cmp_evr(build.evr, current.evr) == 0:
                continue
            for cap, _op, _evr in current.provides:
                names.add(cap)
        return names

    def mentions(self, text: str, caps: set[str]) -> bool:
        for cap in caps:
            if re.search(r"(?<![A-Za-z0-9_.+\-()])" + re.escape(cap) + r"(?![A-Za-z0-9_.+\-()])", text):
                return True
        return False

    def repair(self) -> None:
        if not any(build.requires for build in self.installed.values()):
            self._repair_whatrequires()
            return
        caps = self.replaced_caps()
        if not caps:
            return
        idx = self.index()
        for name, build in self.installed.items():
            if name in self.selected or name in BLOCK:
                continue
            for raw in build.requires:
                if not self.mentions(raw, caps):
                    continue
                if self.raw_met(raw, idx):
                    continue
                if self.force_upgrade(name, f"installed {name} requires {raw}"):
                    return

    def _repair_whatrequires(self) -> None:
        for name, caps in list(self._dropped_caps.items()):
            idx = self.index()
            for cap, op, evr in caps:
                raw = f"{cap} {op} {evr}" if op else cap
                if self.raw_met(raw, idx):
                    continue
                for dep in rpm_whatrequires(raw):
                    if dep in self.selected or dep in BLOCK or dep == name:
                        continue
                    if self.force_upgrade(dep, f"installed {dep} requires {raw}"):
                        return

    def align_container_selinux(self) -> None:
        # selinux-policy-targeted from this folder ships modules that the
        # container-selinux already on a RHEL 10.0 host also owns. The
        # container-selinux in rpm-repo-excluded is the build that matches
        # this policy. Leave it alone when the policy is not moving.
        policy = self.selected.get("selinux-policy")
        if policy is None:
            return
        current = self.installed.get("selinux-policy")
        if current is not None and cmp_evr(policy.evr, current.evr) <= 0:
            return
        self.force_upgrade("container-selinux", "upgrade with selinux-policy")

    def close(self) -> None:
        for _pass in range(40):
            before = {name: build.path for name, build in self.selected.items()}
            for build in list(self.selected.values()):
                for raw in build.requires:
                    self.satisfy(raw)
            self.align_container_selinux()
            self.repair()
            after = {name: build.path for name, build in self.selected.items()}
            if after == before:
                return

    def apply_log(self, text: str) -> None:
        for line in text.splitlines():
            if "nothing provides " in line:
                cap = line.split("nothing provides ", 1)[1]
                cap = cap.split(" needed by ")[0].strip()
                self.ensure_cap(cap)
            if "problem with installed package " in line:
                nevra = line.split("problem with installed package ", 1)[1].split()[0]
                self.force_upgrade(nevra_name(nevra), "installed package conflicts with this upgrade")
            match = re.search(r"package (\S+) from @System requires (.+?)(?:, but none|$)", line)
            if match:
                pkg = nevra_name(match.group(1))
                upgraded = self.force_upgrade(pkg, "installed package conflicts with this upgrade")
                cap = match.group(2).strip()
                # libselinux = 3.8 is the old pin of a package we are replacing.
                # sssd-nfs-idmap = 2.10.2-3 is a different package the host still
                # requires, and nfs-utils cannot be installed without it.
                self.satisfy(cap)
                if upgraded and cap in self.unresolved:
                    self.unresolved.remove(cap)
            file_hit = re.search(r"conflicts with file from package (\S+)", line)
            if file_hit:
                self.force_upgrade(nevra_name(file_hit.group(1).strip(".,")), "file conflict with installed package")
            provided = re.search(r"provided by (\S+) from @System", line)
            if provided:
                self.force_upgrade(nevra_name(provided.group(1).strip(".,")), "installed package conflicts with this upgrade")
        self.close()

    def emit(self) -> list[Build]:
        chosen = []
        for name in sorted(self.selected):
            build = self.selected[name]
            current = self.installed.get(name)
            if current is not None and cmp_evr(build.evr, current.evr) <= 0:
                continue
            chosen.append(build)
            action = "upgrade" if current is not None else "install"
            sys.stderr.write(f"==> {action} {name} {build.label} ({self.why.get(name, action)})\n")
        if self.kept:
            sys.stderr.write("==> folder builds older than the installed package were not used:\n")
            for name in sorted(self.kept):
                sys.stderr.write(f"    {name}\n")
        pending = [item for item in self.unresolved if item not in BLOCK]
        if pending:
            sys.stderr.write("==> nothing in the folder satisfies:\n")
            for item in pending:
                sys.stderr.write(f"    {item}\n")
        return chosen


def item_installed(installed: dict[str, Build], build: Build) -> bool:
    return build.name in installed


def solve(folder, installed, file_exists, dnf_log: str = "", system_caps=None) -> list[Build]:
    solver = Solver(folder, installed, file_exists, system_caps)
    for name in ROOTS:
        solver.add_root(name)
    solver.close()
    if dnf_log:
        solver.apply_log(dnf_log)
    return solver.emit()


def self_test(rpm_dirs) -> None:
    assert rpmvercmp("1.01", "1.1") == 0
    assert rpmvercmp("1.0", "1") > 0
    assert rpmvercmp("2.8.3", "2.8.2") > 0
    assert cmp_evr(parse_evr("1:2.8.3-9.el10"), parse_evr("1:2.8.3-5.el10_2")) > 0
    assert cmp_evr(parse_evr("0:1.36.4-150500.1.1"), parse_evr("0:1.32.13-150500.1.1")) > 0
    assert nevra_name("python3-libselinux-3.8-1.el10.x86_64") == "python3-libselinux"
    assert nevra_name("container-selinux-2:2.235.0-1.el10.noarch") == "container-selinux"

    folder = load_folder(rpm_dirs, [], "x86_64")
    installed = {}
    for name, builds in folder.items():
        installed[name] = max(builds, key=cmp_key)
    missing = set(ROOTS) | {
        "libnfsidmap",
        "gssproxy",
        "libev",
        "libverto",
        "libverto-libev",
        "libnetfilter_cthelper",
        "libnetfilter_cttimeout",
        "libnetfilter_queue",
        "quota",
        "quota-nls",
        "openldap",
        "libevent",
        "lua-libs",
        "keyutils",
    }
    for name in missing:
        installed.pop(name, None)

    def old(name, epoch, version, release, provides, requires):
        build = Build(name, epoch, version, release, "x86_64", "")
        build.provides = provides
        build.requires = requires
        build.full_provides = True
        installed[name] = build

    old(
        "libselinux", 0, "3.8", "1.el10",
        [
            ("libselinux", "=", "3.8-1.el10"),
            ("libselinux(x86-64)", "=", "3.8-1.el10"),
            ("libselinux.so.1()(64bit)", "", ""),
            ("libselinux.so.1(LIBSELINUX_1.0)(64bit)", "", ""),
        ],
        ["libc.so.6()(64bit)"],
    )
    old(
        "python3-libselinux", 0, "3.8", "1.el10",
        [
            ("python3-libselinux", "=", "3.8-1.el10"),
            ("libselinux-python3", "=", "3.8-1.el10"),
            ("libselinux-python3", "", ""),
        ],
        ["libselinux(x86-64) = 3.8-1.el10", "python(abi) = 3.12", "libselinux.so.1()(64bit)"],
    )
    old(
        "libsemanage", 0, "3.8.1", "1.el10_0",
        [
            ("libsemanage", "=", "3.8.1-1.el10_0"),
            ("libsemanage(x86-64)", "=", "3.8.1-1.el10_0"),
            ("libsemanage.so.2()(64bit)", "", ""),
            ("libsemanage.so.2(LIBSEMANAGE_1.0)(64bit)", "", ""),
        ],
        ["libselinux(x86-64) >= 3.8", "libc.so.6()(64bit)"],
    )
    old(
        "python3-libsemanage", 0, "3.8.1", "1.el10_0",
        [("python3-libsemanage", "=", "3.8.1-1.el10_0")],
        ["libsemanage(x86-64) = 3.8.1-1.el10_0", "libselinux-python3", "python(abi) = 3.12"],
    )
    old(
        "libselinux-utils", 0, "3.8", "1.el10",
        [("libselinux-utils", "=", "3.8-1.el10")],
        ["libselinux(x86-64) = 3.8-1.el10"],
    )
    old(
        "policycoreutils", 0, "3.8", "1.el10",
        [("policycoreutils", "=", "3.8-1.el10")],
        ["libselinux-utils", "libsemanage.so.2()(64bit)"],
    )
    old(
        "python3-policycoreutils", 0, "3.8", "1.el10",
        [("python3-policycoreutils", "=", "3.8-1.el10")],
        ["policycoreutils = 3.8-1.el10", "python3-libselinux", "python3-libsemanage", "python(abi) = 3.12"],
    )
    old(
        "libsepol", 0, "3.8", "1.el10",
        [
            ("libsepol", "=", "3.8-1.el10"),
            ("libsepol(x86-64)", "=", "3.8-1.el10"),
            ("libsepol.so.2()(64bit)", "", ""),
        ],
        ["libc.so.6()(64bit)"],
    )
    old(
        "selinux-policy", 0, "40.13.26", "1.el10",
        [("selinux-policy", "=", "40.13.26-1.el10"), ("selinux-policy-base", "=", "40.13.26-1.el10")],
        ["policycoreutils"],
    )
    old(
        "selinux-policy-targeted", 0, "40.13.26", "1.el10",
        [("selinux-policy-targeted", "=", "40.13.26-1.el10"), ("selinux-policy-any", "=", "40.13.26-1.el10")],
        ["selinux-policy = 40.13.26-1.el10", "policycoreutils"],
    )
    plugin = Build("rpm-plugin-selinux", 0, "4.19.1", "1.el10", "x86_64", "")
    plugin.provides = [("rpm-plugin-selinux", "", "")]
    installed["rpm-plugin-selinux"] = plugin
    rpm_libs = Build("rpm-libs", 0, "4.19.1", "1.el10", "x86_64", "")
    rpm_libs.provides = [("rpm-libs", "", "")]
    installed["rpm-libs"] = rpm_libs

    chosen = solve(folder, installed, lambda path: True)
    names = {item.name: item for item in chosen}
    needed = [
        "kubeadm", "kubelet", "kubectl", "kubernetes-cni", "cri-tools",
        "containerd.io", "container-selinux", "nfs-utils", "libnfsidmap",
        "rpcbind", "gssproxy", "conntrack-tools", "socat", "haproxy",
        "nmap", "nmap-ncat", "docker-ce", "docker-ce-cli",
        "libselinux", "libsemanage", "libsepol", "policycoreutils",
        "python3-libselinux", "python3-libsemanage", "python3-policycoreutils",
        "selinux-policy", "selinux-policy-targeted",
    ]
    missing_needed = [name for name in needed if name not in names]
    if missing_needed:
        raise SystemExit(f"self-test missing {missing_needed}")
    if names["kubeadm"].version != "1.36.4":
        raise SystemExit(f"self-test kubeadm {names['kubeadm'].label}")
    if names["libnfsidmap"].release != "9.el10":
        raise SystemExit(f"self-test libnfsidmap {names['libnfsidmap'].label}")
    if names["nfs-utils"].release != "9.el10":
        raise SystemExit(f"self-test nfs-utils {names['nfs-utils'].label}")
    if names["containerd.io"].version != "2.4.2":
        raise SystemExit(f"self-test containerd {names['containerd.io'].label}")
    if "sssd-nfs-idmap" in names:
        raise SystemExit("self-test selected sssd-nfs-idmap")
    for blocked_name in ("glibc", "systemd", "systemd-udev", "gcc", "golang", "kernel"):
        if blocked_name in names:
            raise SystemExit(f"self-test selected {blocked_name}")
    if names["kubeadm"].name in BLOCK or any(item.name in BLOCK for item in chosen):
        raise SystemExit("self-test selected a blocked package")
    for item in chosen:
        current = installed.get(item.name)
        if current is not None and cmp_evr(item.evr, current.evr) < 0:
            raise SystemExit(f"self-test downgraded {item.name}")

    matched = {}
    for name, builds in folder.items():
        matched[name] = max(builds, key=cmp_key)
    matched["rpm-plugin-selinux"] = plugin
    matched["rpm-libs"] = rpm_libs
    only = solve(folder, matched, lambda path: True)
    only_names = sorted(item.name for item in only)
    if only_names:
        raise SystemExit(f"self-test matched host selected {only_names}")

    sssd_host = {name: max(builds, key=cmp_key) for name, builds in folder.items()}
    sssd_host.pop("sssd-nfs-idmap", None)
    sssd_host.pop("libnfsidmap", None)
    sssd_host.pop("nfs-utils", None)
    sssd_log = (
        "package sssd-common-2.10.2-3.el10.x86_64 from @System requires "
        "(sssd-nfs-idmap = 2.10.2-3.el10 if libnfsidmap), but none of the providers can be installed\n"
    )
    sssd_chosen = {item.name: item for item in solve(folder, sssd_host, lambda path: True, sssd_log)}
    idmap = sssd_chosen.get("sssd-nfs-idmap")
    if idmap is None or (idmap.version, idmap.release) != ("2.10.2", "3.el10"):
        label = idmap.label if idmap is not None else "missing"
        raise SystemExit(f"self-test sssd-nfs-idmap {label}")
    if "nfs-utils" not in sssd_chosen or "libnfsidmap" not in sssd_chosen:
        raise SystemExit("self-test dropped nfs-utils while satisfying sssd")
    print(f"self-test ok ({len(chosen)} packages on a 10.0-style host)", file=sys.stderr)


def main() -> None:
    parser = argparse.ArgumentParser(description="Resolve host RPMs for an air-gapped kubeadm node")
    parser.add_argument("--rpm-dir", action="append", required=True)
    parser.add_argument("--extra", action="append", default=[])
    parser.add_argument("--arch", default=os.uname().machine)
    parser.add_argument("--dnf-log", default="")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test(args.rpm_dir)
        return
    folder = load_folder(args.rpm_dir, args.extra, args.arch)
    installed = load_installed_rpm()
    system_caps = load_system_provides()
    if not system_caps:
        for build in installed.values():
            for cap in build.provides:
                system_caps[cap] += 1
    sys.stderr.write(f"==> {len(installed)} installed packages, {sum(system_caps.values())} provides\n")
    log = ""
    if args.dnf_log:
        with open(args.dnf_log, encoding="utf-8", errors="replace") as handle:
            log = handle.read()
    chosen = solve(folder, installed, os.path.lexists, log, system_caps)
    for build in chosen:
        print(build.path)



if __name__ == "__main__":
    main()
