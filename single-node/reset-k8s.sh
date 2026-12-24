#!/bin/bash
# Optional. Not part of the numbered install. Wipe this node so it can kubeadm join again.
# kubeadm reset -f leaves the Node object in the cluster, CNI config, and
# often /etc/kubernetes/pki/ca.crt plus bootstrap-kubelet.conf. The next join
# then stops with "node already exists" or FileAvailable preflight errors.
#
#   sudo ./reset-k8s.sh
#   sudo ./reset-k8s.sh /path/to/admin.conf
#   sudo ./reset-k8s.sh --local
#
# --local only stops kubelet and deletes this host's kubelet.conf, PKI, and
# CNI leftovers. It does not contact the API. 2-prepare-k8s.sh and
# 4-join-k8s.sh use it so a new VM can pass kubeadm join preflight.
#
# The optional kubeconfig is used only to delete this Node and, if this host
# was joined with --control-plane, to drop its etcd member. A worker that
# already ran kubeadm reset no longer has admin.conf; delete the Node from a
# control plane, then run this script, then join without --control-plane.

set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

LOG_FILE="${RESET_LOG_FILE:-/tmp/reset-kubeadm-node.$(hostname -s).log}"
STEP=0
exec > >(tee -a "$LOG_FILE") 2>&1

log()  { printf '\n[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
ok()   { printf '[OK]   %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
err()  { printf '[ERROR] %s\n' "$*"; }

step() {
    STEP=$((STEP + 1))
    printf '\n========== STEP %02d: %s ==========\n' "$STEP" "$*"
}

die() {
    err "$*"
    err "Log: $LOG_FILE"
    exit 1
}

if [[ "${EUID}" -ne 0 ]]; then
    die "Run as root: sudo ./reset-k8s.sh"
fi

NODE_NAME="$(hostname -s)"
FULL_NAME="$(hostname)"
LOCAL_ONLY=0
if [[ "${1:-}" == "--local" ]]; then
    LOCAL_ONLY=1
    shift
fi
KUBECONFIG_SRC="${1:-}"
NODE_DELETED=0
ETCD_REMOVED=0

port_in_use() {
    local port="$1"
    if command -v ss >/dev/null 2>&1; then
        ss -lnt "sport = :${port}" | awk 'NR>1 { found=1 } END { exit !found }'
        return
    fi
    timeout 1 bash -c "echo >/dev/tcp/127.0.0.1/${port}" >/dev/null 2>&1
}

find_kubeconfig() {
    local cand
    if [[ -n "$KUBECONFIG_SRC" && -f "$KUBECONFIG_SRC" ]]; then
        printf '%s\n' "$KUBECONFIG_SRC"
        return 0
    fi
    for cand in \
        /etc/kubernetes/admin.conf \
        /root/.kube/config \
        "${SUDO_USER:+/home/${SUDO_USER}/.kube/config}" \
        /home/admin/.kube/config
    do
        [[ -n "$cand" && -f "$cand" ]] || continue
        printf '%s\n' "$cand"
        return 0
    done
    return 1
}

etcdctl_in_pod() {
    local kc="$1" pod="$2"
    shift 2
    kubectl --kubeconfig "$kc" -n kube-system exec "$pod" -- \
        etcdctl \
        --endpoints=https://127.0.0.1:2379 \
        --cacert=/etc/kubernetes/pki/etcd/ca.crt \
        --cert=/etc/kubernetes/pki/etcd/server.crt \
        --key=/etc/kubernetes/pki/etcd/server.key \
        "$@"
}

remove_cluster_objects() {
    local kc pod line id status name
    kc="$(find_kubeconfig)" || {
        warn "No kubeconfig on this node. The Node object cannot be deleted from here."
        return 0
    }
    log "Using kubeconfig $kc"
    if ! kubectl --kubeconfig "$kc" get --raw=/readyz >/dev/null 2>&1; then
        warn "API is not reachable with $kc. Delete the Node from a control plane."
        return 0
    fi
    for name in "$NODE_NAME" "$FULL_NAME"; do
        if kubectl --kubeconfig "$kc" get node "$name" >/dev/null 2>&1; then
            log "Deleting Node $name"
            if kubectl --kubeconfig "$kc" delete node "$name" --wait=false; then
                NODE_DELETED=1
                ok "Deleted Node $name"
            else
                warn "Could not delete Node $name"
            fi
        fi
    done
    [[ "$NODE_DELETED" -eq 1 ]] || ok "No Node named $NODE_NAME in the cluster"

    pod="$(kubectl --kubeconfig "$kc" -n kube-system get pods -l component=etcd \
        --field-selector=status.phase=Running \
        -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
        | awk -v self="etcd-${NODE_NAME}" '$0 != self && $0 != "" { print; exit }' || true)"
    if [[ -z "$pod" ]]; then
        warn "No other running etcd pod. If this host was a control plane, remove its etcd member from a healthy master."
        return 0
    fi
    log "Checking etcd members via $pod"
    while IFS=, read -r id status name _; do
        id="$(printf '%s' "$id" | tr -d '[:space:]')"
        name="$(printf '%s' "$name" | tr -d '[:space:]')"
        [[ -n "$id" && -n "$name" ]] || continue
        if [[ "$name" == "$NODE_NAME" || "$name" == "$FULL_NAME" ]]; then
            log "Removing etcd member $name ($id)"
            if etcdctl_in_pod "$kc" "$pod" member remove "$id"; then
                ETCD_REMOVED=1
                ok "Removed etcd member $name"
            else
                warn "Could not remove etcd member $name"
            fi
        fi
    done < <(etcdctl_in_pod "$kc" "$pod" member list 2>/dev/null || true)
    [[ "$ETCD_REMOVED" -eq 1 ]] || ok "No etcd member named $NODE_NAME"
}

stop_cri_pods() {
    local cri pods
    cri=""
    if [[ -x /usr/bin/crictl ]]; then
        cri=/usr/bin/crictl
    elif command -v crictl >/dev/null 2>&1; then
        cri="$(command -v crictl)"
    else
        warn "crictl is not installed; leftover containers will stop when kubelet stays stopped"
        return 0
    fi
    pods="$("$cri" pods -q 2>/dev/null || true)"
    if [[ -z "$pods" ]]; then
        ok "No CRI pods left"
        return 0
    fi
    # shellcheck disable=SC2086
    "$cri" stopp $pods >/dev/null 2>&1 || true
    # shellcheck disable=SC2086
    "$cri" rmp $pods >/dev/null 2>&1 || true
    ok "Removed leftover CRI pods"
}

delete_cni_links() {
    local iface name
    ip -o link show | awk -F': ' '{print $2}' | cut -d@ -f1 | while read -r iface; do
        name="${iface%%@*}"
        case "$name" in
            cni0|flannel.1|tunl0|kube-ipvs0|vxlan.calico|cali*|lxc*)
                ip link delete "$name" 2>/dev/null || true
                ;;
        esac
    done
    ok "CNI interfaces removed"
}

unmount_calico_cgroup() {
    local mnt
    while read -r mnt; do
        [[ -n "$mnt" ]] || continue
        umount -l "$mnt" 2>/dev/null || umount -f "$mnt" 2>/dev/null || true
    done < <(awk '$2 ~ "^/var/run/calico" || $2 ~ "^/run/calico" { print $2 }' /proc/mounts | sort -r)
    if mountpoint -q /var/run/calico/cgroup 2>/dev/null; then
        umount -l /var/run/calico/cgroup 2>/dev/null || true
    fi
    if mountpoint -q /run/calico/cgroup 2>/dev/null; then
        umount -l /run/calico/cgroup 2>/dev/null || true
    fi
}

log "reset-k8s.sh starting on ${NODE_NAME}"

if [[ "$LOCAL_ONLY" -eq 1 ]]; then
    log "Local cleanup only. Cluster Node and etcd members are not changed."
else
    step "Delete this Node and its etcd member while credentials still exist"
    remove_cluster_objects
fi

step "Stop and disable kubelet so a reboot cannot rewrite /etc/kubernetes"
systemctl stop kubelet 2>/dev/null || true
systemctl disable kubelet 2>/dev/null || true
systemctl reset-failed kubelet 2>/dev/null || true
ok "kubelet stopped and disabled"

if [[ "$LOCAL_ONLY" -eq 0 ]]; then
    step "kubeadm reset -f"
    if command -v kubeadm >/dev/null 2>&1; then
        kubeadm reset -f --cri-socket unix:///run/containerd/containerd.sock || \
            warn "kubeadm reset returned an error; leftover files will still be removed"
    else
        warn "kubeadm is not installed; removing leftover files only"
    fi
    systemctl stop kubelet 2>/dev/null || true
fi

step "Remove files kubeadm reset leaves behind"
unmount_calico_cgroup
rm -rf /etc/cni/net.d /var/lib/cni /var/lib/etcd /var/lib/kubelet \
       /var/lib/calico /run/flannel /var/lib/kube-proxy \
       /etc/kubernetes/pki /etc/kubernetes/manifests \
       /root/.kube /home/admin/.kube
rm -rf /var/run/calico /run/calico 2>/dev/null || \
    warn "Could not fully remove /var/run/calico; cgroup mount may still be busy"
if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    user_home="$(getent passwd "$SUDO_USER" | cut -d: -f6 || true)"
    [[ -n "$user_home" ]] && rm -rf "${user_home}/.kube"
fi
rm -f /etc/kubernetes/admin.conf \
      /etc/kubernetes/super-admin.conf \
      /etc/kubernetes/kubelet.conf \
      /etc/kubernetes/bootstrap-kubelet.conf \
      /etc/kubernetes/controller-manager.conf \
      /etc/kubernetes/scheduler.conf
mkdir -p /var/lib/kubelet /etc/kubernetes/manifests
systemctl stop kubelet 2>/dev/null || true
systemctl disable kubelet 2>/dev/null || true
ok "Kubernetes certificates, kubeconfig, and CNI state removed"

step "Flush kube-proxy rules and delete CNI interfaces"
if command -v iptables >/dev/null 2>&1; then
    iptables -F || true
    iptables -t nat -F || true
    iptables -t mangle -F || true
    iptables -X || true
fi
if command -v ip6tables >/dev/null 2>&1; then
    ip6tables -F || true
    ip6tables -t nat -F || true
    ip6tables -t mangle -F || true
    ip6tables -X || true
fi
if command -v nft >/dev/null 2>&1; then
    nft flush ruleset || true
fi
if command -v ipvsadm >/dev/null 2>&1; then
    ipvsadm -C || true
fi
delete_cni_links
stop_cri_pods

step "Confirm the files that block the next join are gone"
systemctl stop kubelet 2>/dev/null || true
systemctl disable kubelet 2>/dev/null || true
systemctl reset-failed kubelet 2>/dev/null || true
if [[ -e /etc/kubernetes/kubelet.conf || -e /etc/kubernetes/bootstrap-kubelet.conf || -e /etc/kubernetes/pki/ca.crt || -e /etc/kubernetes/admin.conf ]]; then
    die "kubelet.conf, bootstrap-kubelet.conf, admin.conf, or pki/ca.crt is still present"
fi
if systemctl is-active kubelet >/dev/null 2>&1; then
    die "kubelet is still active and can recreate join files"
fi
if systemctl is-enabled kubelet 2>/dev/null | grep -qx enabled; then
    die "kubelet is still enabled and would start again on reboot"
fi
if port_in_use 10250; then
    die "Port 10250 is still in use"
fi
ok "Join preflight files are gone, kubelet is disabled, and port 10250 is free"

if [[ "$LOCAL_ONLY" -eq 1 ]]; then
    echo "Local kubelet state is clear. kubeadm join can run."
    echo "Log: $LOG_FILE"
    exit 0
fi

echo
echo "This node is clear. A reboot will not bring the old certificates or kubelet back."
echo "After reboot, join with the new commands printed by 3-init-k8s.sh."
echo
echo "Master:"
echo "  sudo ./4-join-k8s.sh <LB>:6443 --token <token> --discovery-token-ca-cert-hash sha256:<hash> --control-plane --certificate-key <key>"
echo
echo "Worker:"
echo "  sudo ./4-join-k8s.sh <LB>:6443 --token <token> --discovery-token-ca-cert-hash sha256:<hash>"
echo
if [[ "$NODE_DELETED" -ne 1 ]]; then
    echo "The Node object is still in the cluster. On a healthy control plane run:"
    echo "  sudo kubectl --kubeconfig /etc/kubernetes/admin.conf delete node ${NODE_NAME}"
fi
if [[ "$ETCD_REMOVED" -ne 1 ]]; then
    echo "If this host was joined with --control-plane, remove its etcd member from a healthy master before joining again:"
    echo "  sudo kubectl --kubeconfig /etc/kubernetes/admin.conf -n kube-system exec etcd-<master> -- etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key member list"
    echo "  Then member remove <id> for ${NODE_NAME}. Do not remove the last remaining member."
fi
case "$NODE_NAME" in
    master-*|*-master|*-master-*)
        echo "Join this host as a control plane. Use the join command from the first master, including --control-plane and --certificate-key."
        ;;
    *)
        echo "Join this host as a worker. Do not pass --control-plane or --certificate-key."
        ;;
esac
echo "Log: $LOG_FILE"
