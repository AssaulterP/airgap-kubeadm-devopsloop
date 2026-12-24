#!/bin/bash
# Host RPMs for an air-gapped kubeadm node (single-node or multi-node).
#
# HCL DevOps Loop uses kubeadm, the NFS subdir provisioner, Emissary, and
# cert-manager. Emissary and cert-manager run in the cluster. This script
# installs the host packages: kubeadm 1.36, containerd, Docker, NFS client
# (nfs-utils, rpcbind), conntrack, socat, HAProxy, nmap, and ncat.
#
# It does not install every RPM in rhel-10-rpms. A package already on the
# host is left as it is. A library is upgraded only when a dependency
# requires a newer build, and installed packages that pin the old build
# move in the same transaction. glibc and systemd are not replaced.
# Longhorn, iSCSI, Istio, and Gateway API are not part of this install.
#
# Do not run host-rpm-solve.py yourself. This script calls it.
# RHEL 10 already has /usr/bin/python3.
#
#   sudo ./1-install-rpms.sh
#
# Run this before 2-prepare-k8s.sh. It does not prepare the node or start Kubernetes.

set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOLVER="$HERE/host-rpm-solve.py"
[[ -f "$SOLVER" ]] || SOLVER="$HERE/../host-rpm-solve.py"
SOLVER_LOG=/var/tmp/install-host-rpms-solver.log
WORK="$(mktemp -d /var/tmp/install-host-rpms.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

log()  { printf '\n[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
info() { printf '==> %s\n' "$*"; }
die()  { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

if [[ "${EUID}" -ne 0 ]]; then
    die "Run as root: sudo $0"
fi
[[ -f "$SOLVER" ]] || die "missing $SOLVER"
command -v python3 >/dev/null 2>&1 || die "python3 is required"
command -v dnf >/dev/null 2>&1 || die "dnf is required"

# rhel-10-rpms is the OS snapshot. rpm-repo has kubeadm 1.36.4, which matches
# the offline images (rhel-10-rpms itself still has kubeadm 1.32.13).
# rpm-repo-excluded has container-selinux, which containerd requires.
RPM_DIRS=()
seen="|"
add_rpm_dir() {
    local dir="$1"
    [[ -d "$dir" ]] || return 0
    dir="$(readlink -f "$dir")"
    [[ "$seen" == *"|$dir|"* ]] && return 0
    if ! find "$dir" -maxdepth 1 -type f -name '*.rpm' -print -quit | grep -q .; then
        return 0
    fi
    RPM_DIRS+=("$dir")
    seen+="$dir|"
}

bases=(
    "$HERE"
    "$HERE/complete-kubeadm-package"
    "$HERE/../complete-kubeadm-package"
    "$HERE/single-node"
)
for base in "${bases[@]}"; do
    [[ -d "$base" ]] || continue
    base="$(readlink -f "$base")"
    add_rpm_dir "$base/rhel-10-rpms"
    add_rpm_dir "$base/rpm-repo"
    add_rpm_dir "$base/rpm-repo-excluded"
done
((${#RPM_DIRS[@]} > 0)) || die "No RPM directory found next to $HERE (need rhel-10-rpms, rpm-repo, and rpm-repo-excluded)"

info "host $(hostname -s) arch $(uname -m)"
for dir in "${RPM_DIRS[@]}"; do
    info "RPM source $dir"
done

transaction_ok() {
    local log="$1"
    if grep -Eq 'Problem:|Problem [0-9]+:|nothing provides|Failed to resolve|conflicting requests|protected packages|Error:' "$log"; then
        return 1
    fi
    if grep -Eq 'Nothing to do\.|Complete!|Transaction [Ss]ummary|Dependencies resolved|Installing:|Upgrading:' "$log"; then
        return 0
    fi
    return 1
}

DNF_OPTS=(--color=never --disableexcludes=all --disablerepo='*' --nogpgcheck --setopt=install_weak_deps=False)
if dnf plugin list --enabled >"$WORK/plugins.txt" 2>/dev/null; then
    if grep -qi versionlock "$WORK/plugins.txt"; then
        DNF_OPTS+=(--disableplugin=versionlock)
        info "versionlock is enabled; ignored for this install"
    fi
fi

solver_args=()
for dir in "${RPM_DIRS[@]}"; do
    solver_args+=(--rpm-dir "$dir")
done

# Each pass used to replace the dnf log. A 32-package set failed because the
# installed Python SELinux packages pin libselinux 3.8. The next pass added
# those four packages, dnf then failed for a different reason, and the pass
# after that forgot them. Keep every pass so a conflict, once reported, stays
# in the transaction.
CUMULATIVE="$WORK/dnf-cumulative.log"
: >"$CUMULATIVE"
show_dnf_error() {
    local log="$1"
    echo "dnf could not solve the host package set. Solver log follows." >&2
    if grep -q '^Error:' "$log"; then
        awk 'BEGIN{p=0} /^Error:/{p=1} p{print}' "$log" >&2
    else
        cat "$log" >&2
    fi
}

log_arg=()
prev=""
solved=0
for pass in 1 2 3 4 5; do
    if ! python3 "$SOLVER" "${solver_args[@]}" --arch "$(uname -m)" "${log_arg[@]}" >"$WORK/paths.txt"; then
        die "could not resolve the host package set"
    fi
    files=()
    while IFS= read -r path; do
        [[ -n "$path" ]] || continue
        files+=("$path")
    done <"$WORK/paths.txt"
    sig=""
    if ((${#files[@]})); then
        sig="$(printf '%s\n' "${files[@]}")"
    fi
    if [[ "$sig" == "$prev" && "$pass" -gt 1 ]]; then
        show_dnf_error "$CUMULATIVE"
        exit 1
    fi
    prev="$sig"
    if ((${#files[@]} == 0)); then
        info "required packages are already installed"
        solved=1
        break
    fi
    info "dependency check $pass (${#files[@]} packages)"
    set +e
    dnf "${DNF_OPTS[@]}" install --assumeno "${files[@]}" >"$WORK/pass.log" 2>&1
    set -e
    cat "$WORK/pass.log" >>"$CUMULATIVE"
    printf '\n' >>"$CUMULATIVE"
    cp -f "$WORK/pass.log" "$SOLVER_LOG"
    if transaction_ok "$WORK/pass.log"; then
        info "installing ${#files[@]} packages"
        set +e
        dnf "${DNF_OPTS[@]}" install -y "${files[@]}"
        rc=$?
        set -e
        (( rc == 0 )) || die "package install failed"
        solved=1
        break
    fi
    log_arg=(--dnf-log "$CUMULATIVE")
done
if (( solved != 1 )); then
    show_dnf_error "$CUMULATIVE"
    die "gave up resolving host packages"
fi

missing=()
for name in kubeadm kubelet kubectl kubernetes-cni cri-tools containerd.io container-selinux \
    nfs-utils libnfsidmap rpcbind gssproxy conntrack-tools socat iptables-nft \
    haproxy nmap nmap-ncat docker-ce docker-ce-cli; do
    if ! rpm -q "$name" >/dev/null 2>&1; then
        missing+=("$name")
    fi
done
((${#missing[@]} == 0)) || die "still not installed: ${missing[*]}"

if systemctl list-unit-files rpcbind.service --no-legend 2>/dev/null | grep -q 'rpcbind.service'; then
    systemctl enable --now rpcbind
    info "rpcbind enabled"
fi
if systemctl list-unit-files nfs-client.target --no-legend 2>/dev/null | grep -q 'nfs-client.target'; then
    systemctl enable --now nfs-client.target || true
fi
# kubeadm uses containerd. Leave docker installed and stopped.
systemctl disable --now docker.socket docker.service 2>/dev/null || true
systemctl mask docker.socket 2>/dev/null || true

info "installed versions:"
rpm -q kubeadm kubelet kubectl kubernetes-cni containerd.io nfs-utils libnfsidmap rpcbind \
    conntrack-tools socat haproxy nmap nmap-ncat docker-ce container-selinux
info "host packages are ready on $(hostname -s)"
