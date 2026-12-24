#!/bin/bash
# Air-gapped kubeadm node prep for an HCL DevOps Loop cluster on RHEL 10.0.
# Run sudo ./1-install-rpms.sh first. This script does not install RPMs.
# It prepares the node (swap, modules, firewalld, sysctl, containerd, crictl,
# image import, CNI binaries):
#   sudo ./2-prepare-k8s.sh
# Loads Kubernetes, Calico, the NFS provisioner, cert-manager, metrics-server,
# and Emissary. Istio, Gateway API, and Longhorn are not loaded.
# Copy untar.tar.gz (or already-extracted complete-kubeadm-package/) next to
# these scripts. /etc/hosts is assumed already updated.

set -euo pipefail
# sudo on RHEL replaces PATH with secure_path, which omits /usr/local/bin.
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

### Logging (verbose, no silent failures) ###
#==========================================#

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="${PREPARE_LOG_FILE:-/tmp/prepare-nodes-4-kubeadm.$(hostname -s).log}"
STEP=0
FAILED=0

exec > >(tee -a "$LOG_FILE") 2>&1

log()  { printf '\n[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
ok()   { printf '[OK]   %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
err()  { printf '[ERROR] %s\n' "$*"; FAILED=1; }

run() {
    log "CMD: $*"
    "$@"
}

step() {
    STEP=$((STEP + 1))
    printf '\n========== STEP %02d: %s ==========\n' "$STEP" "$*"
}

die() {
    err "$*"
    err "Log: $LOG_FILE"
    exit 1
}

avail_kb() {
    local path="$1"
    df -Pk "$path" 2>/dev/null | awk 'NR==2 {print $4}'
}

# systemd returns exit code 1 for masked units; never use is-enabled in a pipefail pipeline.
kill_firewalld() {
    log "Stopping, disabling, and masking firewalld"
    ${SUDO} systemctl stop firewalld.service 2>/dev/null || true
    ${SUDO} systemctl stop firewalld.socket 2>/dev/null || true
    ${SUDO} systemctl disable firewalld.service 2>/dev/null || true
    ${SUDO} systemctl disable --now firewalld.service 2>/dev/null || true
    ${SUDO} systemctl mask --now firewalld.service 2>/dev/null || true
    ${SUDO} systemctl mask firewalld.socket 2>/dev/null || true
    if command -v iptables >/dev/null 2>&1; then
        ${SUDO} iptables -F FIREWALLD 2>/dev/null || true
    fi
    local enabled_state active_state
    enabled_state="$(${SUDO} systemctl is-enabled firewalld.service 2>/dev/null || true)"
    active_state="$(${SUDO} systemctl is-active firewalld.service 2>/dev/null || true)"
    log "firewalld is-enabled=${enabled_state:-unknown} is-active=${active_state:-unknown}"
    ${SUDO} systemctl status firewalld.service --no-pager -l 2>&1 | head -20 || true
    if [[ -z "$enabled_state" && -z "$active_state" ]]; then
        ok "firewalld is not installed; no service to mask"
        return 0
    fi
    if [[ "$enabled_state" != "masked" ]]; then
        die "firewalld is not masked (is-enabled=$enabled_state)"
    fi
    if [[ "$active_state" == "active" ]]; then
        die "firewalld is still active"
    fi
    ok "firewalld is stopped, disabled, and masked"
}

SUDO=""
if [[ "${EUID}" -ne 0 ]]; then
    SUDO="sudo"
    command -v sudo >/dev/null 2>&1 || die "Run as root, or install sudo."
fi

trap 'rc=$?; if [[ $rc -ne 0 ]]; then err "Script aborted at line ${BASH_LINENO[0]} (exit $rc). Log: $LOG_FILE"; fi' ERR

log "2-prepare-k8s.sh starting"
log "host=$(hostname)  user=$(id -un)  script_dir=$SCRIPT_DIR"
log "log_file=$LOG_FILE"
log "kernel=$(uname -r)  os=$(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-unknown}" || echo unknown)"
run date
run uname -a
log "Current /etc/hosts (not modified by this script):"
${SUDO} cat /etc/hosts || true

### Unpack airgap bundle (untar.tar.gz -> complete-kubeadm-package) ###
#=====================================================================#

step "Locate and extract untar.tar.gz on this node"
BUNDLE_TAR=""
CURRENT_USER="${USER:-$(id -un 2>/dev/null || echo root)}"
SEARCH_DIRS=(
    "$SCRIPT_DIR"
    "$PWD"
    "$HOME"
    "$HOME/offline"
    "/home/${CURRENT_USER}"
    "/home/${CURRENT_USER}/offline"
    "/root"
    "/root/offline"
    "/opt"
    "/var/tmp"
    "/tmp"
)
BUNDLE_NAMES=(
    "untar.tar.gz"
    "untar.tra.gz"
    "untar.tgz"
    "complete-kubeadm-package.tar.gz"
)

if [[ -n "${UNTAR_ARCHIVE:-}" && -f "${UNTAR_ARCHIVE}" ]]; then
    BUNDLE_TAR="$(readlink -f "$UNTAR_ARCHIVE")"
    log "Using UNTAR_ARCHIVE=$BUNDLE_TAR"
fi

if [[ -z "$BUNDLE_TAR" ]]; then
    for dir in "${SEARCH_DIRS[@]}"; do
        [[ -d "$dir" ]] || continue
        for name in "${BUNDLE_NAMES[@]}"; do
            if [[ -f "$dir/$name" ]]; then
                BUNDLE_TAR="$(readlink -f "$dir/$name")"
                break 2
            fi
        done
    done
fi

archive_contains_package() {
    local cand="$1"
    local listing
    listing="$(tar -tzf "$cand" 2>/dev/null || true)"
    grep -q 'complete-kubeadm-package/' <<<"$listing"
}

if [[ -z "$BUNDLE_TAR" ]]; then
    log "Named archive not found; scanning search dirs for a tar that contains complete-kubeadm-package/"
    for dir in "${SEARCH_DIRS[@]}"; do
        [[ -d "$dir" ]] || continue
        shopt -s nullglob
        for cand in "$dir"/*.tar.gz "$dir"/*.tgz "$dir"/*.tra.gz; do
            [[ -f "$cand" ]] || continue
            log "Checking archive contents: $cand"
            if archive_contains_package "$cand"; then
                BUNDLE_TAR="$(readlink -f "$cand")"
                break 2
            fi
        done
    done
fi

EXTRACT_DIR="$SCRIPT_DIR"
if [[ -n "$BUNDLE_TAR" ]]; then
    EXTRACT_DIR="$(dirname "$BUNDLE_TAR")"
    ok "Found bundle archive: $BUNDLE_TAR ($(${SUDO} du -h "$BUNDLE_TAR" | awk '{print $1}'))"
    log "Extract directory: $EXTRACT_DIR"
    log "Archive top-level entries:"
    tar -tzf "$BUNDLE_TAR" 2>/dev/null | awk -F/ 'NF<=2 {print}' | head -40 || true
    log "Extracting (verbose) $BUNDLE_TAR -> $EXTRACT_DIR"
    run tar -xzvf "$BUNDLE_TAR" -C "$EXTRACT_DIR"
    ok "Extraction finished"
else
    warn "No untar.tar.gz (or equivalent) found beside the script."
    warn "Will use an already-extracted complete-kubeadm-package/ if present."
fi

PKG_ROOT=""
CANDIDATE_ROOTS=(
    "${EXTRACT_DIR}/complete-kubeadm-package"
    "${SCRIPT_DIR}/complete-kubeadm-package"
    "${SCRIPT_DIR}/../complete-kubeadm-package"
    "${PWD}/complete-kubeadm-package"
    "${HOME}/complete-kubeadm-package"
    "${HOME}/offline/complete-kubeadm-package"
    "/home/${CURRENT_USER}/complete-kubeadm-package"
    "/home/${CURRENT_USER}/offline/complete-kubeadm-package"
    "$SCRIPT_DIR"
    "$PWD"
)
for root in "${CANDIDATE_ROOTS[@]}"; do
    if [[ -f "${root}/k8s-images.tar" ]] && { [[ -d "${root}/rpm-repo" ]] || [[ -f "${root}/rpm-repo.tar.gz" ]]; }; then
        PKG_ROOT="$(readlink -f "$root")"
        break
    fi
done
if [[ -z "$PKG_ROOT" && -n "$BUNDLE_TAR" ]]; then
    found_rpm="$(find "$EXTRACT_DIR" -maxdepth 4 \( -type f -name rpm-repo.tar.gz -o -type d -name rpm-repo \) 2>/dev/null | head -n1 || true)"
    if [[ -n "$found_rpm" ]]; then
        if [[ -d "$found_rpm" ]]; then
            PKG_ROOT="$(readlink -f "$(dirname "$found_rpm")")"
        else
            PKG_ROOT="$(readlink -f "$(dirname "$found_rpm")")"
        fi
    fi
fi
[[ -n "$PKG_ROOT" ]] || die "complete-kubeadm-package not found. Copy untar.tar.gz next to this script, or extract complete-kubeadm-package/ beside it (needs k8s-images.tar + rpm-repo/ or rpm-repo.tar.gz)."
ok "Package root: $PKG_ROOT"
run ls -lah "$PKG_ROOT"

### Disable swap immediately and permanently ###
#==============================================#

step "Disable swap immediately and permanently"
run ${SUDO} swapoff -a || true
if [[ -f /etc/fstab ]]; then
    run ${SUDO} cp -a /etc/fstab "/etc/fstab.bak.$(date +%Y%m%d%H%M%S)"
    ${SUDO} sed -i.bak-k8s -E 's|^([^#].*\sswap\s.*)$|# \1|g' /etc/fstab
    log "fstab swap lines after edit:"
    grep -n -E 'swap|swapfile' /etc/fstab || log "No swap entries remain in /etc/fstab"
fi
# zram devices if present (do not mask swap.target — that unit is part of systemd)
if [[ -e /dev/zram0 ]]; then
    ${SUDO} swapoff /dev/zram0 2>/dev/null || true
fi
run ${SUDO} swapoff -a || true
if ${SUDO} swapon --show | grep -q .; then
    warn "Swap still visible after swapoff:"
    ${SUDO} swapon --show
else
    ok "Swap is off"
fi
run ${SUDO} free -h

### Load required kernel modules ###
#==================================#

try_modprobe() {
    local m="$1" ko=""
    if ${SUDO} modprobe "$m"; then
        return 0
    fi
    ko="$(find "/lib/modules/$(uname -r)" -name "${m}.ko*" 2>/dev/null | head -n1 || true)"
    if [[ -n "$ko" ]]; then
        log "modprobe $m failed; inserting $ko"
        ${SUDO} insmod "$ko" && return 0
        ${SUDO} modprobe "$m" && return 0
    fi
    return 1
}

install_kernel_modules_for_br_netfilter() {
    local krel repo
    krel="$(uname -r)"
    repo="${PKG_ROOT}/rpm-repo"
    if [[ ! -d "$repo" && -f "${PKG_ROOT}/rpm-repo.tar.gz" ]]; then
        log "Extracting rpm-repo to search for kernel-modules matching ${krel}"
        ${SUDO} mkdir -p "$repo"
        ${SUDO} tar -xzf "${PKG_ROOT}/rpm-repo.tar.gz" -C "${PKG_ROOT}"
    fi
    if [[ ! -d "$repo" ]]; then
        warn "rpm-repo not present; cannot install kernel-modules for br_netfilter"
        return 1
    fi
    local found=()
    local rpm
    while IFS= read -r rpm; do
        [[ -n "$rpm" ]] && found+=("$rpm")
    done < <(find "$repo" -type f \( \
        -name "kernel-modules-extra-${krel}.rpm" -o \
        -name "kernel-modules-core-${krel}.rpm" -o \
        -name "kernel-modules-${krel}.rpm" -o \
        -name "kernel-modules*${krel}*.rpm" \
        \) 2>/dev/null | sort -u)
    if [[ ${#found[@]} -eq 0 ]]; then
        warn "No kernel-modules RPM in rpm-repo for kernel ${krel} (AWS RHEL AMIs often omit br_netfilter)"
        return 1
    fi
    log "Installing kernel-modules RPMs so br_netfilter can load:"
    printf '  %s\n' "${found[@]}"
    if ! ${SUDO} rpm -Uvh --replacepkgs --oldpackage "${found[@]}"; then
        ${SUDO} rpm -ivh --replacepkgs --oldpackage "${found[@]}" || return 1
    fi
    ${SUDO} depmod -a "$krel" || true
}

step "Load overlay, br_netfilter, and nf_conntrack kernel modules (persistent)"
CONTAINERD_SNAPSHOTTER="overlayfs"
BRIDGE_NETFILTER_AVAILABLE=0
modules_to_load=()

try_modprobe overlay && { ok "Kernel module available: overlay"; modules_to_load+=(overlay); } || warn "Kernel module unavailable: overlay"
try_modprobe nf_conntrack && { ok "Kernel module available: nf_conntrack"; modules_to_load+=(nf_conntrack); } || warn "Kernel module unavailable: nf_conntrack"

# RHEL 10.1 AWS kernels often omit br_netfilter unless kernel-modules-extra is installed.
# Some CNI dataplanes expect /proc/sys/net/bridge/bridge-nf-call-iptables when present.
try_modprobe bridge || true
if try_modprobe br_netfilter && [[ -e /proc/sys/net/bridge/bridge-nf-call-iptables ]]; then
    ok "Kernel module available: br_netfilter"
    modules_to_load+=(br_netfilter)
    BRIDGE_NETFILTER_AVAILABLE=1
else
    warn "br_netfilter not in this kernel; trying matching kernel-modules RPM from rpm-repo"
    if install_kernel_modules_for_br_netfilter; then
        try_modprobe bridge || true
        if try_modprobe br_netfilter && [[ -e /proc/sys/net/bridge/bridge-nf-call-iptables ]]; then
            ok "Kernel module available after RPM install: br_netfilter"
            modules_to_load+=(br_netfilter)
            BRIDGE_NETFILTER_AVAILABLE=1
        fi
    fi
fi

if [[ ! -d /sys/module/overlay ]]; then
    CONTAINERD_SNAPSHOTTER="native"
    warn "overlay is unavailable; containerd will use the slower native snapshotter"
fi
if [[ "$BRIDGE_NETFILTER_AVAILABLE" -eq 1 ]]; then
    ok "Bridge netfilter is available; bridge filtering sysctls will be enabled"
else
    warn "br_netfilter is still unavailable. Prefer installing kernel-modules-extra when possible."
    warn "If you have RH subscription on this AMI, also: dnf install kernel-modules-extra-$(uname -r)"
fi
if [[ ${#modules_to_load[@]} -gt 0 ]]; then
    printf '%s\n' "${modules_to_load[@]}" | ${SUDO} tee /etc/modules-load.d/k8s.conf
else
    ${SUDO} rm -f /etc/modules-load.d/k8s.conf
    log "No loadable Kubernetes kernel modules require persistence"
fi
ok "Kernel modules loaded"

### Disable firewalld permanently (100%) ###
#==========================================#

step "Stop, disable, and mask firewalld permanently"
# Kill the daemon first so ports are not filtered during the rest of setup.
${SUDO} systemctl stop firewalld.service 2>/dev/null || true
${SUDO} systemctl stop firewalld.socket 2>/dev/null || true
if command -v firewall-cmd >/dev/null 2>&1; then
    ${SUDO} firewall-cmd --state 2>/dev/null || log "firewall-cmd: not running (expected)"
fi
# Disable + mask so a reboot or package reinstall cannot start it again.
${SUDO} systemctl disable firewalld.service 2>/dev/null || true
${SUDO} systemctl disable --now firewalld.service 2>/dev/null || true
${SUDO} systemctl mask --now firewalld.service 2>/dev/null || true
${SUDO} systemctl mask firewalld.socket 2>/dev/null || true
# Drop leftover direct rules if iptables/nft backends were used by firewalld.
if command -v iptables >/dev/null 2>&1; then
    log "Flushing firewalld leftover iptables chains (kube-proxy/CNI will recreate what they need later)"
    ${SUDO} iptables -F FIREWALLD 2>/dev/null || true
fi
log "firewalld unit status:"
${SUDO} systemctl is-enabled firewalld.service 2>&1 || true
${SUDO} systemctl is-active firewalld.service 2>&1 || true
${SUDO} systemctl status firewalld.service --no-pager -l 2>&1 | head -40 || true
enabled_state="$(${SUDO} systemctl is-enabled firewalld.service 2>/dev/null || true)"
active_state="$(${SUDO} systemctl is-active firewalld.service 2>/dev/null || true)"
if [[ -z "$enabled_state" && -z "$active_state" ]]; then
    ok "firewalld unit is not installed; continuing without masking"
elif [[ "$enabled_state" != "masked" ]]; then
    die "firewalld is not masked (is-enabled=$enabled_state). Refusing to continue."
fi
if [[ "$active_state" == "active" ]]; then
    die "firewalld is still active. Refusing to continue."
fi
ok "firewalld is stopped, disabled, and masked"

### Set required sysctl parameters ###
#====================================#

step "Set Kubernetes sysctl parameters persistently"
# Calico IPIP (tunl0): strict rp_filter drops a packet that arrives on
# enp0s3 when the return route is the tunnel. all.rp_filter is the max
# of the two, so both must be 0. /etc/sysctl.conf sets 1 and is applied
# after this file, so the values are written again after sysctl --system.
sysctl_config="net.ipv4.ip_forward                 = 1
net.ipv4.conf.all.rp_filter        = 0
net.ipv4.conf.default.rp_filter    = 0
"
sysctl_names=(net.ipv4.ip_forward net.ipv4.conf.all.rp_filter net.ipv4.conf.default.rp_filter)
if [[ "$BRIDGE_NETFILTER_AVAILABLE" -eq 1 && -e /proc/sys/net/bridge/bridge-nf-call-iptables && -e /proc/sys/net/bridge/bridge-nf-call-ip6tables ]]; then
    sysctl_config+="net.bridge.bridge-nf-call-iptables  = 1\nnet.bridge.bridge-nf-call-ip6tables = 1\n"
    sysctl_names+=(net.bridge.bridge-nf-call-iptables net.bridge.bridge-nf-call-ip6tables)
else
    log "Bridge netfilter sysctls are unavailable; configuring IPv4 forwarding only"
fi
# Remove the filename used by older script versions so unsupported bridge
# settings cannot be reapplied on this host or during a future reboot.
${SUDO} rm -f /etc/sysctl.d/k8s.conf
printf '%b' "$sysctl_config" | ${SUDO} tee /etc/sysctl.d/99-kubernetes.conf
run ${SUDO} sysctl --system
# /etc/sysctl.conf is applied after /etc/sysctl.d, so enforce the required
# forwarding value once more and leave the late-sorting file authoritative.
run ${SUDO} sysctl -w net.ipv4.ip_forward=1
run ${SUDO} sysctl -w net.ipv4.conf.all.rp_filter=0
run ${SUDO} sysctl -w net.ipv4.conf.default.rp_filter=0
if [[ -e /proc/sys/net/ipv4/conf/enp0s3/rp_filter ]]; then
    run ${SUDO} sysctl -w net.ipv4.conf.enp0s3.rp_filter=0
fi
if [[ -e /proc/sys/net/ipv4/conf/tunl0/rp_filter ]]; then
    run ${SUDO} sysctl -w net.ipv4.conf.tunl0.rp_filter=0
fi
run ${SUDO} sysctl "${sysctl_names[@]}"
${SUDO} sysctl -n net.ipv4.ip_forward | grep -qx 1 || die "net.ipv4.ip_forward could not be enabled"
${SUDO} sysctl -n net.ipv4.conf.all.rp_filter | grep -qx 0 || die "net.ipv4.conf.all.rp_filter is not 0"
ok "sysctl applied"

### Locate package root (this extracted folder) ###
#=================================================#

step "Verify RPM archive and container image tarballs in extracted package"
RPM_ARCHIVE="${PKG_ROOT}/rpm-repo.tar.gz"
REPO_DIR="${PKG_ROOT}/rpm-repo"
K8S_IMAGE_TAR="${PKG_ROOT}/k8s-images.tar"
CALICO_IMAGE_TAR="${PKG_ROOT}/calico/calico-images.tar"
NFS_PROVISIONER_IMAGE_TAR="${PKG_ROOT}/nfs-provisioner/nfs-provisioner-v4.0.2.tar"
CNI_PLUGINS_TAR="${PKG_ROOT}/cni/cni-plugins-linux-amd64-v1.9.1.tgz"

# Only the real containerd image archives should be imported into containerd.
# cni-plugins-linux-amd64-v1.9.1.tgz is a binary tarball for the CNI plugin binaries, not an OCI image.
# Istio, Gateway API, and Longhorn are not part of a DevOps Loop cluster.
REQUIRED_IMAGE_TARS=(
    "${K8S_IMAGE_TAR}"
    "${CALICO_IMAGE_TAR}"
    "${NFS_PROVISIONER_IMAGE_TAR}"
    "${PKG_ROOT}/cert-manager/cert-manager-images.tar"
    "${PKG_ROOT}/matrix/metrics-server.tar"
    "${PKG_ROOT}/emissary/emissary-crds_3.9.1.tar"
    "${PKG_ROOT}/emissary/emissary-ingressemissary3.12.2.tar"
    "${PKG_ROOT}/emissary/kubectl-1-5-10.tar"
)
OPTIONAL_IMAGE_TARS=()
IMAGE_TARS=("${REQUIRED_IMAGE_TARS[@]}")
SKIPPED_OPTIONAL_TARS=()
CNI_BIN_TARS=(
    "${CNI_PLUGINS_TAR}"
)

log "Package root: $PKG_ROOT"
run ls -lah "$PKG_ROOT"

if [[ -f "$RPM_ARCHIVE" ]]; then
    ok "Found RPM archive (install via 1-install-rpms.sh): $RPM_ARCHIVE ($(${SUDO} du -h "$RPM_ARCHIVE" | awk '{print $1}'))"
elif [[ -d "$REPO_DIR" ]]; then
    ok "Found rpm-repo directory (install via 1-install-rpms.sh): $REPO_DIR"
else
    warn "RPM archive/dir not found here; ensure 1-install-rpms.sh already ran on this node"
fi

missing_images=0
for img in "${REQUIRED_IMAGE_TARS[@]}"; do
    if [[ -f "$img" ]]; then
        ok "Found required image tar: $img ($(${SUDO} du -h "$img" | awk '{print $1}'))"
    else
        err "Missing required image tar: $img"
        missing_images=1
    fi
done
for img in "${OPTIONAL_IMAGE_TARS[@]}"; do
    if [[ -f "$img" ]]; then
        ok "Found optional image tar: $img ($(${SUDO} du -h "$img" | awk '{print $1}'))"
    else
        warn "Optional image tar not present (kubeadm prep will continue): $img"
    fi
done
for bin_tar in "${CNI_BIN_TARS[@]}"; do
    if [[ -f "$bin_tar" ]]; then
        ok "Found CNI binary tar: $bin_tar ($(${SUDO} du -h "$bin_tar" | awk '{print $1}'))"
    else
        err "Missing CNI binary tar: $bin_tar"
        missing_images=1
    fi
done
log "Not loading Istio images, Gateway API CRDs, or Longhorn images"
[[ "$missing_images" -eq 0 ]] || die "One or more required image tarballs are missing."

### Install RPMs, then verify ###
#==============================#

step "Check host RPMs"
command -v kubeadm >/dev/null 2>&1 || die "kubeadm is missing. Run sudo ./1-install-rpms.sh on this node first."
command -v kubelet >/dev/null 2>&1 || die "kubelet is missing. Run sudo ./1-install-rpms.sh on this node first."
command -v kubectl >/dev/null 2>&1 || die "kubectl is missing. Run sudo ./1-install-rpms.sh on this node first."
ok "Host RPMs are already installed"

step "Verify kubeadm, NFS, HAProxy, nmap, and ncat"
for pkg in kubeadm kubelet kubectl kubernetes-cni containerd.io \
    conntrack-tools socat \
    nfs-utils rpcbind libnfsidmap gssproxy \
    haproxy nmap nmap-ncat; do
    if rpm -q "$pkg"; then
        ok "rpm present: $(rpm -q "$pkg")"
    else
        die "Required package not installed: $pkg"
    fi
done
command -v mount.nfs >/dev/null 2>&1 || die "mount.nfs is missing. nfs-utils did not install."
command -v haproxy >/dev/null 2>&1 || die "haproxy binary missing"
command -v nmap >/dev/null 2>&1 || die "nmap binary missing"
command -v ncat >/dev/null 2>&1 || die "ncat binary missing"
command -v socat >/dev/null 2>&1 || die "socat binary missing"
command -v conntrack >/dev/null 2>&1 || die "conntrack binary missing"
run ${SUDO} rpm -qa | grep -E 'kube|containerd|cri-tools|conntrack' | sort || true
command -v kubeadm >/dev/null && run kubeadm version || die "kubeadm binary missing"
command -v kubelet >/dev/null && run kubelet --version || die "kubelet binary missing"
command -v kubectl >/dev/null && run kubectl version --client --output=yaml || run kubectl version --client
ok "RPM install and verify complete"

step "Enable NFS host service (rpcbind)"
command -v mount.nfs >/dev/null 2>&1 || die "mount.nfs is missing. nfs-utils did not install."
${SUDO} systemctl list-unit-files rpcbind.service --no-legend 2>/dev/null | grep -q 'rpcbind.service' \
    || die "rpcbind.service is missing. rpcbind did not install."
${SUDO} systemctl enable --now rpcbind
${SUDO} systemctl is-active rpcbind | grep -qx active || die "rpcbind is not active"
ok "rpcbind enabled and active"

### Configure container runtime ###
#=================================#

step "Configure containerd (SystemdCgroup=true) and enable kubelet"
run ${SUDO} mkdir -p /etc/containerd
log "Generating default containerd config"
${SUDO} containerd config default | ${SUDO} tee /etc/containerd/config.toml >/dev/null
# containerd 1.x and 2.x both emit SystemdCgroup; force true everywhere it appears.
${SUDO} sed -i 's/SystemdCgroup = false/SystemdCgroup = true/g' /etc/containerd/config.toml
if [[ "$CONTAINERD_SNAPSHOTTER" == "native" ]]; then
    ${SUDO} sed -i 's/snapshotter = "overlayfs"/snapshotter = "native"/g' /etc/containerd/config.toml
fi
# Airgap: sandbox image must match the pause tag in k8s-images.tar
if grep -q 'sandbox_image' /etc/containerd/config.toml; then
    ${SUDO} sed -i 's|sandbox_image = ".*"|sandbox_image = "registry.k8s.io/pause:3.10.2"|g' /etc/containerd/config.toml
fi
log "SystemdCgroup and sandbox_image settings:"
${SUDO} grep -n -E 'SystemdCgroup|snapshotter|sandbox_image' /etc/containerd/config.toml || warn "Could not find expected runtime settings in config.toml"
if ! grep -q 'SystemdCgroup = true' /etc/containerd/config.toml; then
    die "SystemdCgroup was not set to true in /etc/containerd/config.toml"
fi
if [[ "$CONTAINERD_SNAPSHOTTER" == "native" ]] && ! grep -q 'snapshotter = "native"' /etc/containerd/config.toml; then
    die "containerd native snapshotter was requested but was not configured"
fi

# Docker CE is in the RPM set; keep it from owning the node so kubeadm uses containerd CRI.
${SUDO} systemctl disable --now docker.socket docker.service 2>/dev/null || true
${SUDO} systemctl mask docker.socket 2>/dev/null || true

# kubeadm init on Ubuntu uploads resolvConf=/run/systemd/resolve/resolv.conf.
# RHEL does not use systemd-resolved at that path; kubelet then cannot create
# any pod sandbox (CNI pods stay Init:0/2). Point the path at /etc/resolv.conf.
if [[ ! -e /run/systemd/resolve/resolv.conf ]]; then
    log "RHEL/non-Ubuntu: mapping kubelet resolvConf path to /etc/resolv.conf"
    printf 'd /run/systemd/resolve 0755 root root -\nL /run/systemd/resolve/resolv.conf - - - - /etc/resolv.conf\n' | ${SUDO} tee /etc/tmpfiles.d/kubelet-resolv.conf >/dev/null
    ${SUDO} systemd-tmpfiles --create /etc/tmpfiles.d/kubelet-resolv.conf
    ok "Created /run/systemd/resolve/resolv.conf -> /etc/resolv.conf"
fi

# A new VM, or a clone, often still has kubelet.conf and kubelet on port 10250.
# kubeadm join treats both as fatal. Remove them unless this host is the live
# control plane (its advertise-address is a local IP and the API is ready).
host_is_this_control_plane() {
    local adv
    [[ -f /etc/kubernetes/manifests/kube-apiserver.yaml ]] || return 1
    [[ -f /etc/kubernetes/admin.conf ]] || return 1
    adv="$(grep -oE 'advertise-address=[0-9.]+' /etc/kubernetes/manifests/kube-apiserver.yaml | head -n 1 | cut -d= -f2)"
    [[ -n "$adv" ]] || return 1
    hostname -I | grep -qw "$adv" || return 1
    timeout 3 bash -c "echo >/dev/tcp/${adv}/6443" >/dev/null 2>&1 || return 1
    kubectl --kubeconfig /etc/kubernetes/admin.conf --server="https://${adv}:6443" --request-timeout=8s get --raw=/readyz >/dev/null 2>&1
}

if host_is_this_control_plane; then
    ok "This host is the live control plane; kubelet files kept"
else
    log "Clearing leftover kubelet.conf and port 10250 so this node can join"
    [[ -f "${SCRIPT_DIR}/reset-k8s.sh" ]] || die "Missing ${SCRIPT_DIR}/reset-k8s.sh"
    bash "${SCRIPT_DIR}/reset-k8s.sh" --local
fi

run ${SUDO} systemctl daemon-reload
run ${SUDO} systemctl enable containerd
run ${SUDO} systemctl restart containerd
run ${SUDO} systemctl enable kubelet
if [[ -f /etc/kubernetes/kubelet.conf ]]; then
    run ${SUDO} systemctl restart kubelet
else
    ${SUDO} systemctl stop kubelet 2>/dev/null || true
    ${SUDO} systemctl reset-failed kubelet 2>/dev/null || true
    ok "kubelet is enabled and stopped until kubeadm init or join"
fi

log "Waiting for containerd to become ready"
ready=0
for i in $(seq 1 45); do
    if ${SUDO} ctr version >/dev/null 2>&1 && ${SUDO} ctr -n k8s.io images ls >/dev/null 2>&1; then
        ready=1
        break
    fi
    log "Waiting for containerd CRI namespace... ($i/45)"
    sleep 2
done
[[ "$ready" -eq 1 ]] || die "containerd did not become ready in time"
run ${SUDO} systemctl is-active containerd
run ${SUDO} ctr version
ok "containerd is ready"

step "Install crictl and point it at containerd"
CRICTL_TAR=""
for cand in \
    "${PKG_ROOT}/crictl-v1.37.0-linux-amd64.tar.gz" \
    "${SCRIPT_DIR}/crictl-v1.37.0-linux-amd64.tar.gz" \
    "${SCRIPT_DIR}/complete-kubeadm-package/crictl-v1.37.0-linux-amd64.tar.gz"
do
    if [[ -f "$cand" ]]; then
        CRICTL_TAR="$(readlink -f "$cand")"
        break
    fi
done
if [[ -z "$CRICTL_TAR" ]]; then
    shopt -s nullglob
    for cand in "${PKG_ROOT}"/crictl-*.tar.gz "${SCRIPT_DIR}"/crictl-*.tar.gz; do
        [[ -f "$cand" ]] || continue
        CRICTL_TAR="$(readlink -f "$cand")"
        break
    done
    shopt -u nullglob
fi
[[ -n "$CRICTL_TAR" ]] || die "Missing crictl tarball under ${PKG_ROOT} (expected crictl-v1.37.0-linux-amd64.tar.gz)"
ok "Found crictl archive: $CRICTL_TAR"
CRICTL_TMP="$(mktemp -d)"
tar -xzf "$CRICTL_TAR" -C "$CRICTL_TMP"
CRICTL_BIN="$(find "$CRICTL_TMP" -type f -name crictl | head -n 1)"
[[ -n "$CRICTL_BIN" ]] || die "crictl binary not found inside $CRICTL_TAR"
# /usr/bin is on RHEL sudo secure_path. /usr/local/bin is not.
${SUDO} install -m 0755 "$CRICTL_BIN" /usr/bin/crictl
${SUDO} mkdir -p /usr/local/bin
${SUDO} ln -sfn /usr/bin/crictl /usr/local/bin/crictl
rm -rf "$CRICTL_TMP"
if command -v restorecon >/dev/null 2>&1; then
    ${SUDO} restorecon -v /usr/bin/crictl || true
fi
printf '%s\n' \
    'runtime-endpoint: unix:///run/containerd/containerd.sock' \
    'image-endpoint: unix:///run/containerd/containerd.sock' \
    'timeout: 10' \
    'debug: false' \
    | ${SUDO} tee /etc/crictl.yaml >/dev/null
[[ -x /usr/bin/crictl ]] || die "crictl was not installed to /usr/bin/crictl"
run ${SUDO} /usr/bin/crictl version
ok "crictl is installed and using /run/containerd/containerd.sock"

### Load ALL offline container images into k8s.io ###
#===================================================#

step "Import offline container images into containerd namespace k8s.io"
imported=0

import_image_tar() {
    local img="$1"
    local optional="${2:-0}"
    local tar_kb need_kb free_kb
    [[ -f "$img" ]] || {
        if [[ "$optional" -eq 1 ]]; then
            warn "Optional image tar missing; skipping: $img"
            SKIPPED_OPTIONAL_TARS+=("$img")
            return 0
        fi
        die "Required image tar missing: $img"
    }
    tar_kb="$(${SUDO} du -k "$img" | awk '{print $1}')"
    # Overlay extract needs the tar plus unpacked layers. Require 1.5x + 512MiB.
    need_kb=$((tar_kb + tar_kb / 2 + 524288))
    free_kb="$(avail_kb /var/lib/containerd)"
    [[ -n "$free_kb" ]] || free_kb="$(avail_kb /)"
    log "Disk for import: free=${free_kb:-unknown} KiB  tar=${tar_kb} KiB  need>=${need_kb} KiB  path=$img"
    if [[ -n "$free_kb" && "$free_kb" -lt "$need_kb" ]]; then
        if [[ "$optional" -eq 1 ]]; then
            warn "Not enough disk to import $img (free ${free_kb} KiB < ${need_kb} KiB). Skipping optional images. Grow the root or /var/lib/containerd volume and re-run to load Longhorn/Istio later."
            SKIPPED_OPTIONAL_TARS+=("$img")
            return 0
        fi
        die "Not enough disk to import required image tar $img (free ${free_kb} KiB < ${need_kb} KiB)"
    fi
    log "Importing $img"
    # Airgap tarballs are often linux/amd64 only. --all-platforms fails first
    # with missing blobs; import the native platform instead.
    if ${SUDO} ctr -n k8s.io images import "$img"; then
        ok "Imported $img"
        imported=$((imported + 1))
        return 0
    fi
    warn "import failed for $img ; retrying with --all-platforms"
    if ${SUDO} ctr -n k8s.io images import --all-platforms "$img"; then
        ok "Imported $img (--all-platforms)"
        imported=$((imported + 1))
        return 0
    fi
    if [[ "$optional" -eq 1 ]]; then
        warn "Failed to import optional image tar $img; kubeadm prep continues"
        SKIPPED_OPTIONAL_TARS+=("$img")
        return 0
    fi
    die "Failed to import required image tar $img"
}

for img in "${REQUIRED_IMAGE_TARS[@]}"; do
    import_image_tar "$img" 0
done
for img in "${OPTIONAL_IMAGE_TARS[@]}"; do
    import_image_tar "$img" 1
done
log "Imported $imported required/optional image archives"
# The kubectl tarball was saved under an old registry name. Alias it locally
# so the chart uses docker.io/library/kubectl, the same way the other tars
# are used under the name they already have.
if ${SUDO} ctr -n k8s.io images ls -q | grep -Fxq 'registry.devopsloop.in:443/loopimages/kubectl:1.5.10'; then
    ${SUDO} ctr -n k8s.io images tag \
        registry.devopsloop.in:443/loopimages/kubectl:1.5.10 \
        docker.io/library/kubectl:1.5.10 || true
fi
if [[ ${#SKIPPED_OPTIONAL_TARS[@]} -gt 0 ]]; then
    warn "Skipped optional image tars:"
    for img in "${SKIPPED_OPTIONAL_TARS[@]}"; do
        warn "  - $img"
    done
fi
log "Images now present in k8s.io:"
${SUDO} ctr -n k8s.io images ls

step "Install CNI plugin binaries from the offline archive"
for bin_tar in "${CNI_BIN_TARS[@]}"; do
    [[ -f "$bin_tar" ]] || continue
    if [[ ! -d /opt/cni/bin ]]; then
        ${SUDO} mkdir -p /opt/cni/bin
    fi
    log "Extracting CNI binaries from $bin_tar"
    ${SUDO} tar -xzf "$bin_tar" -C /opt/cni
    ${SUDO} chmod +x /opt/cni/bin/*
    ok "Installed CNI binaries from $bin_tar"
done

list_tarball_image_refs() {
    local tar_path="$1"
    python3 - "$tar_path" <<'PY'
import json, re, sys, tarfile

IMAGE_REF_RE = re.compile(
    r'(?:[A-Za-z0-9._-]+(?:\.[A-Za-z0-9._-]+)+|[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)+)/(?:[A-Za-z0-9._/-]+)(?::[A-Za-z0-9._-]+)?'
)


def is_likely_image_ref(ref):
    ref = (ref or '').strip()
    if not ref:
        return False
    if ref.startswith('sha256:'):
        return False
    if ref.startswith('containerd.io/distribution.source.'):
        return False
    if ' ' in ref or '\t' in ref or '://' in ref:
        return False
    if ref.count('/') < 1:
        return False
    if ref.startswith(('docker.io/', 'ghcr.io/', 'quay.io/', 'registry.k8s.io/')):
        return True
    if '.io/' in ref or '.com/' in ref or '.net/' in ref:
        return True
    return False


def main():
    tar_path = sys.argv[1]
    refs = set()

    try:
        with tarfile.open(tar_path, 'r:*') as tf:
            names = tf.getnames()

            if 'manifest.json' in names:
                try:
                    payload = tf.extractfile('manifest.json').read()
                    data = json.loads(payload or '[]')
                    if isinstance(data, list):
                        for item in data:
                            for ref in item.get('RepoTags') or []:
                                refs.add(ref)
                            for ref in item.get('RepoDigests') or []:
                                refs.add(ref)
                except Exception:
                    pass

            if 'index.json' in names:
                try:
                    payload = tf.extractfile('index.json').read()
                    data = json.loads(payload or '{}')
                    manifests = data.get('manifests') or []
                    for entry in manifests:
                        ann = entry.get('annotations') or {}
                        for key in ('io.containerd.image.name', 'org.opencontainers.image.ref.name'):
                            ref = ann.get(key)
                            if ref:
                                refs.add(ref)
                        digest = entry.get('digest')
                        if digest:
                            refs.add(digest)
                except Exception:
                    pass

            for name in names:
                if not name.endswith('.json'):
                    continue
                try:
                    payload = tf.extractfile(name).read()
                except Exception:
                    continue
                text = payload.decode('utf-8', 'ignore')
                for match in re.findall(
                    r'(?:(?:[A-Za-z0-9._-]+\.)+[A-Za-z0-9._-]+(?:/[A-Za-z0-9._/-]+)?(?::[A-Za-z0-9._-]+)?)',
                    text,
                ):
                    if is_likely_image_ref(match):
                        refs.add(match.strip())
                for match in IMAGE_REF_RE.findall(text):
                    if is_likely_image_ref(match):
                        refs.add(match.strip())

    except Exception:
        pass

    for ref in sorted(refs):
        if is_likely_image_ref(ref):
            print(ref)

if __name__ == '__main__':
    main()
PY
}

step "Verify expected image names are present"
REQUIRED_PATTERNS=(
    'registry.k8s.io/pause'
    'registry.k8s.io/kube-apiserver'
    'registry.k8s.io/kube-controller-manager'
    'registry.k8s.io/kube-scheduler'
    'registry.k8s.io/kube-proxy'
    'registry.k8s.io/etcd'
    'registry.k8s.io/coredns/coredns:v1.14.2'
    'docker.io/calico/node:v3.28.0'
    'docker.io/calico/cni:v3.28.0'
    'docker.io/calico/kube-controllers:v3.28.0'
    'registry.k8s.io/sig-storage/nfs-subdir-external-provisioner:v4.0.2'
    'cert-manager-controller'
    'metrics-server'
    'emissary'
)
OPTIONAL_PATTERNS=()
img_ls="$(${SUDO} ctr -n k8s.io images ls -q)"
verify_fail=0
for pat in "${REQUIRED_PATTERNS[@]}"; do
    if grep -F "$pat" <<<"$img_ls" >/dev/null; then
        ok "Found image matching: $pat"
    else
        err "Missing required image matching: $pat"
        verify_fail=1
    fi
done
for pat in "${OPTIONAL_PATTERNS[@]}"; do
    if grep -F "$pat" <<<"$img_ls" >/dev/null; then
        ok "Found optional image matching: $pat"
    else
        warn "Optional image not loaded (ok on small disks): $pat"
    fi
done

# Strict tar audit for the DevOps Loop image tarballs. Istio and Longhorn
# are not imported.
strict_missing=0
strict_missing_refs=()
seen_refs=()
for img_tar in "${REQUIRED_IMAGE_TARS[@]}"; do
    [[ -f "$img_tar" ]] || continue
    mapfile -t tar_refs < <(list_tarball_image_refs "$img_tar" || true)
    for ref in "${tar_refs[@]}"; do
        [[ -n "$ref" ]] || continue
        if [[ " ${seen_refs[*]} " == *" $ref "* ]]; then
            continue
        fi
        seen_refs+=("$ref")
        if ! grep -F "$ref" <<<"$img_ls" >/dev/null; then
            strict_missing_refs+=("$ref")
            strict_missing=1
        fi
    done
done
if [[ "$strict_missing" -eq 1 ]]; then
    warn "The following image refs were found in the offline tarballs but not present in containerd:"
    for ref in "${strict_missing_refs[@]}"; do
        warn "  - $ref"
    done
    verify_fail=1
else
    ok "All discovered image refs from the offline tarballs were imported into containerd"
fi

# Re-import if specific required images are still missing. This catches airgap bundle issues
# where a tar exists but a required image name is absent from containerd.
if [[ "$verify_fail" -ne 0 ]]; then
    reimport_tars=()
    for tar in "${K8S_IMAGE_TAR}" "${CALICO_IMAGE_TAR}" "${NFS_PROVISIONER_IMAGE_TAR}"; do
        if [[ -f "$tar" ]]; then
            reimport_tars+=("$tar")
        else
            warn "Required image tar missing; skipping re-import: $tar"
        fi
    done
    if [[ ${#reimport_tars[@]} -gt 0 ]]; then
        for tar in "${reimport_tars[@]}"; do
            warn "Re-importing missing required image(s) from: $tar"
            if ! ${SUDO} ctr -n k8s.io images import --all-platforms "$tar"; then
                ${SUDO} ctr -n k8s.io images import "$tar" || die "Failed to import $tar"
            fi
        done
    else
        err "No required image tarballs were available for re-import."
    fi
    img_ls="$(${SUDO} ctr -n k8s.io images ls -q)"
    verify_fail=0
    for pat in "${REQUIRED_PATTERNS[@]}"; do
        if grep -F "$pat" <<<"$img_ls" >/dev/null; then
            ok "Verified after re-import: $pat"
        else
            err "Still missing after re-import: $pat"
            verify_fail=1
        fi
    done
fi
[[ "$verify_fail" -eq 0 ]] || die "One or more expected images were not loaded."

### Final verification ###
#========================#

step "Final checks (must all pass)"
${SUDO} systemctl is-active containerd | grep -qx active || die "containerd is not active"
${SUDO} systemctl is-enabled kubelet | grep -Eq 'enabled|alias' || die "kubelet is not enabled"
if [[ ! -f /etc/kubernetes/kubelet.conf ]]; then
    if ${SUDO} systemctl is-active kubelet | grep -qx active; then
        die "kubelet is running without kubelet.conf"
    fi
    if ${SUDO} ss -lnt 'sport = :10250' | awk 'NR>1 { found=1 } END { exit !found }'; then
        die "Port 10250 is in use. kubeadm join would fail."
    fi
    ok "No kubelet.conf and port 10250 is free"
fi
# Use same robust check as mid-script validation (line ~59) to avoid grep whitespace issues
firewalld_state="$(${SUDO} systemctl is-enabled firewalld.service 2>/dev/null || true)"
if [[ -n "$firewalld_state" ]]; then
    [[ "$firewalld_state" == "masked" ]] || die "firewalld is not masked (is-enabled=$firewalld_state)"
fi
if ${SUDO} swapon --show | grep -q .; then
    die "Swap is still enabled"
fi
${SUDO} sysctl -n net.ipv4.ip_forward | grep -qx 1 || die "net.ipv4.ip_forward is not enabled"
ok "containerd=active  kubelet=enabled  firewalld=masked-or-absent  swap=off  ip_forward=1"

printf '\n========== NODE PREP COMPLETE ==========\n'
log "Host: $(hostname)"
log "Log file: $LOG_FILE"
log "RPMs were installed by this script"
log "Next (control plane only, after ALL nodes finish this script): kubeadm init --image-repository registry.k8s.io ..."
log "Images loaded: Calico CNI, nfs-provisioner, cert-manager, metrics-server, emissary-ingress. Istio, Gateway API, and Longhorn were not loaded."
ok "Reached last line successfully."
exit 0

