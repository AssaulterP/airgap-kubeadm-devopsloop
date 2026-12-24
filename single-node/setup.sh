#!/usr/bin/env bash
# One command for a single-node HCL DevOps Loop cluster.
# Installs RPMs, prepares the node, creates the cluster, removes the
# control-plane taint, and deploys cert-manager, metrics-server, and Emissary
# on this machine.
#
#   sudo ./setup.sh
#
# Optional: point storage at an existing NFS server instead of this node.
#   sudo NFS_SERVER=10.0.0.5 NFS_PATH=/data ./setup.sh

set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

cd "$(dirname "${BASH_SOURCE[0]}")"
[[ "${EUID}" -eq 0 ]] || { echo "Run as root: sudo ./setup.sh" >&2; exit 1; }

echo "Single-node setup: RPMs, kubeadm, then Loop add-ons on this machine."
if [[ -f /etc/kubernetes/admin.conf ]]; then
    echo "Control plane config already exists. Skipping RPM install, node prep, and kubeadm init."
else
    bash ./1-install-rpms.sh
    bash ./2-prepare-k8s.sh
    bash ./3-init-k8s.sh
fi

export KUBECONFIG=/etc/kubernetes/admin.conf
NODE_IP="$(hostname -I | awk '{print $1}')"
if [[ -z "${NFS_SERVER:-}" ]]; then
    NFS_PATH="${NFS_PATH:-/nfs-storage}"
    mkdir -p "$NFS_PATH"
    chmod 0777 "$NFS_PATH"
    if command -v getenforce >/dev/null 2>&1 && [[ "$(getenforce)" != "Disabled" ]]; then
        setsebool -P nfs_export_all_rw on 2>/dev/null || true
        chcon -R -t public_content_rw_t "$NFS_PATH" 2>/dev/null || true
    fi
    mark_begin="# single-node-nfs begin"
    mark_end="# single-node-nfs end"
    tmp="$(mktemp)"
    if [[ -f /etc/exports ]]; then
        awk -v b="$mark_begin" -v e="$mark_end" '
            $0==b {skip=1; next}
            $0==e {skip=0; next}
            skip {next}
            {print}
        ' /etc/exports > "$tmp"
    else
        : > "$tmp"
    fi
    {
        cat "$tmp"
        printf '%s\n%s *(rw,sync,no_subtree_check,no_root_squash,insecure)\n%s\n' \
            "$mark_begin" "$NFS_PATH" "$mark_end"
    } > /etc/exports
    rm -f "$tmp"
    systemctl enable --now rpcbind
    systemctl enable --now nfs-server
    exportfs -rav
    export NFS_SERVER="$NODE_IP"
    export NFS_PATH
    echo "NFS export ${NFS_SERVER}:${NFS_PATH}"
fi

bash ./5-prepare-loop.sh
bash ./verify-loop.sh
echo "Single-node cluster is ready on ${NODE_IP}."
