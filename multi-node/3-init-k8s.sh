#!/usr/bin/env bash
set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The same script is in single-node/ and multi-node/. Only the folder name differs.
SINGLE_NODE=0
[[ "$(basename "$SCRIPT_DIR")" == "single-node" ]] && SINGLE_NODE=1

if [[ "$SINGLE_NODE" -eq 1 ]]; then
    LB_IP="${1:-$(hostname -I | awk '{print $1}')}"
    echo "Single node. API address is ${LB_IP}. Workloads run on this node."
else
    if [[ $# -lt 1 || -z "${1:-}" ]]; then
        echo "Usage: sudo bash $0 <LB_IP>"
        echo "Example: sudo bash $0 192.168.69.17"
        echo "The load-balancer IP is required. Join commands must never use this node's IP."
        exit 1
    fi
    LB_IP="$1"
fi
PKG_ROOT="${SCRIPT_DIR}"
CANDIDATE_ROOTS=(
    "${SCRIPT_DIR}"
    "${SCRIPT_DIR}/complete-kubeadm-package"
    "${SCRIPT_DIR}/../complete-kubeadm-package"
    "${PWD}"
    "${PWD}/complete-kubeadm-package"
    "$HOME"
    "$HOME/complete-kubeadm-package"
    "$HOME/offline/complete-kubeadm-package"
    "/home/ec2-user/offline/complete-kubeadm-package"
    "/home/redhat"
    "/home/redhat/complete-kubeadm-package"
    "/home/redhat/offline/complete-kubeadm-package"
)

for root in "${CANDIDATE_ROOTS[@]}"; do
    if [[ -f "${root}/calico/calico.yaml" && -f "${root}/k8s-images.tar" ]]; then
        PKG_ROOT="$(readlink -f "$root")"
        break
    fi
done

CALICO_MANIFEST="${PKG_ROOT}/calico/calico.yaml"

if [[ "${EUID}" -ne 0 ]]; then
    echo "Please run as root."
    echo "Example: sudo bash $0 ${LB_IP}"
    exit 1
fi

if [[ ! -f "${CALICO_MANIFEST}" ]]; then
    echo "Missing Calico manifest under extracted bundle structure."
    echo "Expected file: ${PKG_ROOT}/calico/calico.yaml"
    echo "Checked candidates: ${CANDIDATE_ROOTS[*]}"
    exit 1
fi

K8S_IMAGE_TAR="${PKG_ROOT}/k8s-images.tar"
CALICO_IMAGE_TAR="${PKG_ROOT}/calico/calico-images.tar"
NFS_PROVISIONER_IMAGE_TAR="${PKG_ROOT}/nfs-provisioner/nfs-provisioner-v4.0.2.tar"

if [[ ! -f "${K8S_IMAGE_TAR}" ]]; then
    echo "Missing kubeadm image tar: ${K8S_IMAGE_TAR}"
    exit 1
fi
if [[ ! -f "${CALICO_IMAGE_TAR}" ]]; then
    echo "Missing Calico image tar: ${CALICO_IMAGE_TAR}"
    exit 1
fi

# A failed init leaves admin.conf behind while nothing listens on 6443.
# kubeadm reset does not remove etcd data, CNI files, or kube-proxy rules.
# Those leftovers make the next init fail with "connection refused".
reset_partial_control_plane() {
    echo "Removing the partial control plane (etcd, CNI, kubelet, kube-proxy rules)"
    kubeadm reset -f || true
    systemctl stop kubelet || true
    systemctl disable kubelet || true
    rm -rf /etc/cni/net.d /var/lib/cni /var/lib/etcd /var/lib/kubelet
    mkdir -p /var/lib/kubelet /var/lib/containerd /etc/kubernetes/manifests
    rm -rf /etc/kubernetes/pki /root/.kube /home/admin/.kube
    rm -f /etc/kubernetes/admin.conf /etc/kubernetes/super-admin.conf \
          /etc/kubernetes/kubelet.conf /etc/kubernetes/bootstrap-kubelet.conf \
          /etc/kubernetes/controller-manager.conf /etc/kubernetes/scheduler.conf
    if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        local user_home
        user_home="$(getent passwd "$SUDO_USER" | cut -d: -f6)"
        [[ -n "$user_home" ]] && rm -rf "${user_home}/.kube"
    fi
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
    modprobe overlay 2>/dev/null || true
    modprobe br_netfilter 2>/dev/null || true
    systemctl restart containerd
    local i cap
    for i in $(seq 1 30); do
        if ctr version >/dev/null 2>&1; then
            break
        fi
        sleep 2
    done
    ctr version >/dev/null 2>&1 || {
        echo "containerd did not come back after the cleanup."
        exit 1
    }
    cap="$(df -B1 /var/lib/containerd 2>/dev/null | awk 'NR==2 {print $2}')"
    if [[ -z "${cap}" || "${cap}" == "0" ]]; then
        echo "containerd image disk reports 0 bytes. Restarting containerd."
        systemctl restart containerd
        sleep 3
        cap="$(df -B1 /var/lib/containerd 2>/dev/null | awk 'NR==2 {print $2}')"
    fi
    if [[ -z "${cap}" || "${cap}" == "0" ]]; then
        echo "ERROR: /var/lib/containerd has no filesystem capacity, so kubelet will not start kube-apiserver."
        df -h / /var /var/lib/containerd || true
        exit 1
    fi
    if command -v crictl >/dev/null 2>&1; then
        crictl version >/dev/null 2>&1 || echo "[WARN] crictl cannot reach containerd yet"
    fi
}

# Reuse the airgap bundle: if the required kubeadm and Calico images are absent from containerd,
# import the offline tarballs first. This matches 2-prepare-k8s.sh.
# Always import the CoreDNS image from the k8s bundle as a separate explicit verification step.
required_patterns=(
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
)
images_in_ctr="$(ctr -n k8s.io images ls -q 2>/dev/null || true)"
missing_images=0
for pat in "${required_patterns[@]}"; do
    if ! grep -F "$pat" <<<"$images_in_ctr" >/dev/null 2>&1; then
        missing_images=1
        break
    fi
done

if [[ "$missing_images" -eq 1 ]]; then
    echo "Required Kubernetes/Calico/CoreDNS images are not present in containerd; importing offline bundle(s)."
    for tar in "${K8S_IMAGE_TAR}" "${CALICO_IMAGE_TAR}"; do
        if [[ ! -f "$tar" ]]; then
            echo "Missing image tar: $tar"
            exit 1
        fi
        # Airgap tarballs are linux/amd64. --all-platforms fails on missing blobs.
        if ! ctr -n k8s.io images import "$tar"; then
            echo "Import failed for $tar; retrying with --all-platforms."
            ctr -n k8s.io images import --all-platforms "$tar"
        fi
    done
    if [[ -f "${NFS_PROVISIONER_IMAGE_TAR}" ]]; then
        echo "Importing nfs-provisioner image (preloaded for later Helm install)."
        ctr -n k8s.io images import "${NFS_PROVISIONER_IMAGE_TAR}" || \
          ctr -n k8s.io images import --all-platforms "${NFS_PROVISIONER_IMAGE_TAR}" || \
          echo "[WARN] nfs-provisioner image import failed; load later from nfs-provisioner/"
    fi
    if ! grep -F 'registry.k8s.io/coredns/coredns:v1.14.2' <<<"$(ctr -n k8s.io images ls -q 2>/dev/null || true)" >/dev/null 2>&1; then
        echo "CoreDNS image still missing after importing the k8s bundle; importing coredns explicitly."
        ctr -n k8s.io images import "${K8S_IMAGE_TAR}" || ctr -n k8s.io images import --all-platforms "${K8S_IMAGE_TAR}"
    fi
else
    echo "Required Kubernetes, Calico, and CoreDNS images already present in containerd; skipping import."
    if [[ -f "${NFS_PROVISIONER_IMAGE_TAR}" ]] && \
       ! grep -F 'nfs-subdir-external-provisioner' <<<"$(ctr -n k8s.io images ls -q 2>/dev/null || true)" >/dev/null 2>&1; then
        echo "Importing nfs-provisioner image (preloaded for later Helm install)."
        ctr -n k8s.io images import "${NFS_PROVISIONER_IMAGE_TAR}" || \
          ctr -n k8s.io images import --all-platforms "${NFS_PROVISIONER_IMAGE_TAR}" || true
    fi
fi

NODE_IP="$(hostname -I | awk '{print $1}')"
CTRL_ENDPOINT="${LB_IP}:6443"

# Fresh RHEL 10.0 deploy. An existing admin.conf or PKI belongs to another
# install. kubeadm init must create new certificates, not reuse those files.
if [[ -f /etc/kubernetes/admin.conf || -d /etc/kubernetes/pki || -d /var/lib/etcd || -n "$(ls -A /etc/kubernetes/manifests 2>/dev/null || true)" ]]; then
    echo "Existing control-plane config or certificates found."
    echo "Removing them. This init creates a new cluster certificate."
    reset_partial_control_plane
fi

img_cap="$(df -B1 /var/lib/containerd 2>/dev/null | awk 'NR==2 {print $2}')"
    if [[ -z "${img_cap}" || "${img_cap}" == "0" ]]; then
        echo "containerd image disk reports 0 bytes. Restarting containerd before init."
        modprobe overlay 2>/dev/null || true
        systemctl restart containerd
        sleep 3
        img_cap="$(df -B1 /var/lib/containerd 2>/dev/null | awk 'NR==2 {print $2}')"
    fi
if [[ -z "${img_cap}" || "${img_cap}" == "0" ]]; then
    echo "ERROR: /var/lib/containerd has no filesystem capacity, so kubelet will not start kube-apiserver."
    df -h / /var /var/lib/containerd || true
    exit 1
fi

echo "== Initializing Kubernetes control-plane in HA mode with LB endpoint =="
    echo "This node advertise address: ${NODE_IP}"
    echo "Cluster API / join endpoint (LB): ${CTRL_ENDPOINT}"
    run_kubeadm_init() {
        kubeadm init \
            --kubernetes-version=v1.36.4 \
            --apiserver-advertise-address="${NODE_IP}" \
            --control-plane-endpoint="${CTRL_ENDPOINT}" \
            --pod-network-cidr=10.244.0.0/16 \
            --image-repository=registry.k8s.io \
            --cri-socket=unix:///run/containerd/containerd.sock
    }
    if ! run_kubeadm_init; then
        echo "kubeadm init failed: kube-apiserver did not accept connections on ${NODE_IP}:6443."
        if command -v crictl >/dev/null 2>&1; then
            crictl ps -a || true
            crictl pods || true
        fi
        echo "Cleaning etcd, CNI, and kube-proxy rules, then retrying init once."
        reset_partial_control_plane
    run_kubeadm_init
fi

mkdir -p "$HOME/.kube" /root/.kube
cp -f /etc/kubernetes/admin.conf /root/.kube/config
cp -f /etc/kubernetes/admin.conf "$HOME/.kube/config"
chown "$(id -u)":"$(id -g)" "$HOME/.kube/config"
if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    USER_HOME="$(getent passwd "$SUDO_USER" | cut -d: -f6)"
    if [[ -n "$USER_HOME" ]]; then
        mkdir -p "${USER_HOME}/.kube"
        cp -f /etc/kubernetes/admin.conf "${USER_HOME}/.kube/config"
        chown "${SUDO_USER}:${SUDO_USER}" "${USER_HOME}/.kube/config"
    fi
fi

# admin.conf points at the LB. Post-init work must use this node's
# apiserver until HAProxy can route 6443. Do not wait on the LB.
LOCAL_KUBECONFIG="/root/.kube/admin-local.conf"
awk -v ip="$NODE_IP" '
    $1 == "server:" { print "    server: https://" ip ":6443"; next }
    { print }
' /etc/kubernetes/admin.conf > "$LOCAL_KUBECONFIG"
export KUBECONFIG="$LOCAL_KUBECONFIG"
echo "Using local API https://${NODE_IP}:6443 for CNI and join-token commands"

for i in $(seq 1 120); do
    if kubectl get --raw=/readyz >/dev/null 2>&1; then
        break
    fi
    echo "Waiting for local Kubernetes API https://${NODE_IP}:6443 ... ($i/120)"
    sleep 2
done

if ! kubectl get --raw=/readyz >/dev/null 2>&1; then
    echo "Local Kubernetes API https://${NODE_IP}:6443 did not become ready in time."
    echo "Showing recent kubelet / control-plane status..."
    kubectl get nodes || true
    systemctl status kubelet --no-pager -l || true
    exit 1
fi
echo "Local API is ready."

if ! timeout 5 bash -c "echo >/dev/tcp/${LB_IP}/6443" 2>/dev/null; then
    echo "[WARN] LB ${LB_IP}:6443 is not reachable from this node."
    echo "[WARN] HAProxy on the LB must have master-1:6443 UP."
    echo "[WARN] Join commands still use the LB. Fix HAProxy before joining other nodes."
else
    echo "LB ${LB_IP}:6443 is reachable."
fi

echo "== Deploying Calico CNI =="
if ! kubectl apply -f "${CALICO_MANIFEST}"; then
    echo "kubectl apply failed; retrying with validation disabled to avoid premature API-server OpenAPI issues."
    kubectl apply --validate=false -f "${CALICO_MANIFEST}"
fi

# Upstream Felix binds its health server to the hostname "localhost".
# On an air-gapped node that name is a DNS lookup. resolv.conf points at
# 1.1.1.1, the lookup times out, and the readiness probe restarts calico-node.
# FELIX_HEALTHHOST: the default "localhost" is a DNS lookup to 1.1.1.1.
# IP_AUTODETECTION_METHOD: pick the address used to reach the LB, so the
# node IP stays on 192.168.56.0/24 when another NIC exists.
echo "Pinning Felix health to 127.0.0.1 and node IP via ${LB_IP}"
if ! kubectl -n kube-system set env ds/calico-node \
      FELIX_HEALTHHOST=127.0.0.1 \
      IP_AUTODETECTION_METHOD="can-reach=${LB_IP}"; then
    echo "[WARN] Could not set calico-node env; health checks or node IP selection may be wrong"
fi

# RHEL 10: empty kube-proxy mode is iptables and resets node→pod
# connections (metrics-server probes die with "connection reset by peer").
echo "Setting kube-proxy mode=nftables"
if kubectl -n kube-system get cm kube-proxy >/dev/null 2>&1; then
    proxy_mode="$(kubectl -n kube-system get cm kube-proxy -o go-template='{{index .data "config.conf"}}' \
        | awk '/^mode:/{gsub(/"/,"",$2); print $2; exit}')"
    if [[ "$proxy_mode" == "nftables" ]]; then
        echo "kube-proxy mode is already nftables"
    else
        kubectl -n kube-system get cm kube-proxy -o yaml \
          | sed -e 's/mode: ""/mode: "nftables"/' \
                -e 's/mode: "iptables"/mode: "nftables"/' \
                -e 's/mode: iptables/mode: "nftables"/' \
          | kubectl apply -f - || echo "[WARN] Could not set kube-proxy mode"
        kubectl -n kube-system rollout restart ds/kube-proxy || true
        kubectl -n kube-system rollout status ds/kube-proxy --timeout=180s || \
          echo "[WARN] kube-proxy rollout not finished yet"
    fi
fi

for i in $(seq 1 30); do
    if kubectl -n kube-system get ds calico-node >/dev/null 2>&1; then
        break
    fi
    sleep 2
done
if ! kubectl -n kube-system rollout status daemonset/calico-node --timeout=180s; then
    echo "[WARN] calico-node is not Ready."
    echo "[WARN] Check: kubectl -n kube-system logs -l k8s-app=calico-node -c calico-node --tail=40"
fi
kubectl -n kube-system rollout status deploy/calico-kube-controllers --timeout=180s || \
  echo "[WARN] calico-kube-controllers not Ready yet"
kubectl -n kube-system rollout status deploy/coredns --timeout=180s || \
  echo "[WARN] CoreDNS not Ready yet; check: kubectl -n kube-system logs -l k8s-app=kube-dns"

echo
# kubeadm token create follows KUBECONFIG, which we pointed at this node's
# local API. Always rewrite the join host to the LB, even if kubeadm
# printed NODE_IP, hostname, or another interface address.
JOIN_CMD="$(kubeadm token create --print-join-command | tr -d '\r')"
JOIN_CMD="$(printf '%s\n' "$JOIN_CMD" | sed -E "s#(kubeadm join[[:space:]]+)[^[:space:]]+#\1${LB_IP}:6443#")"
if [[ "$JOIN_CMD" != *" ${LB_IP}:6443 "* && "$JOIN_CMD" != *" ${LB_IP}:6443" ]]; then
    echo "ERROR: join command is not using LB ${LB_IP}:6443"
    echo "Got: ${JOIN_CMD}"
    exit 1
fi
CERT_KEY="$(kubeadm init phase upload-certs --upload-certs 2>/dev/null | grep -E '^[0-9a-f]{64}$' | tail -n 1)"
if [[ ! "$CERT_KEY" =~ ^[0-9a-f]{64}$ ]]; then
    echo "ERROR: could not create a new certificate key for control-plane joins."
    exit 1
fi

JOIN_ARGS="${JOIN_CMD#kubeadm join }"
MASTER_JOIN="sudo kubeadm join ${JOIN_ARGS} --control-plane --certificate-key ${CERT_KEY}"
WORKER_JOIN="sudo kubeadm join ${JOIN_ARGS}"
MASTER_SCRIPT="sudo ./4-join-k8s.sh ${JOIN_ARGS} --control-plane --certificate-key ${CERT_KEY}"
WORKER_SCRIPT="sudo ./4-join-k8s.sh ${JOIN_ARGS}"

cat > "${SCRIPT_DIR}/join-commands.txt" <<EOF
Master:
${MASTER_JOIN}

Worker:
${WORKER_JOIN}

Master (clears old kubelet files first):
${MASTER_SCRIPT}

Worker (clears old kubelet files first):
${WORKER_SCRIPT}
EOF
chmod 600 "${SCRIPT_DIR}/join-commands.txt"

if [[ "$SINGLE_NODE" -eq 1 ]]; then
    kubectl taint nodes --all node-role.kubernetes.io/control-plane:NoSchedule- >/dev/null 2>&1 || true
    kubectl taint nodes --all node-role.kubernetes.io/master:NoSchedule- >/dev/null 2>&1 || true
    echo "Control-plane taints removed. Deployments schedule on this node."
fi

printf '\n============================================================\n'
printf 'First master node is ready. New certificates were created for this cluster.\n'
printf 'Cluster API / join endpoint is ALWAYS the LB: %s:6443\n' "${LB_IP}"
printf 'Do not join other nodes until: curl -vk https://%s:6443/livez\n' "${LB_IP}"
printf '\n'
printf 'Master join:\n%s\n' "${MASTER_JOIN}"
printf '\n'
printf 'Worker join:\n%s\n' "${WORKER_JOIN}"
printf '\n'
printf 'Saved to %s/join-commands.txt\n' "${SCRIPT_DIR}"
printf '============================================================\n\n'

