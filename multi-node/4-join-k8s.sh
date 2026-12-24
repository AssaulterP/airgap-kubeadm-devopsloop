#!/bin/bash
# Join one fresh RHEL 10.0 node. Old kubelet certificates are removed first.
# Run the command printed by 3-init-k8s.sh. This script prints both
# the master command and the worker command before it joins.
#
# Master:
#   sudo ./4-join-k8s.sh <LB>:6443 --token <token> \
#     --discovery-token-ca-cert-hash sha256:<hash> \
#     --control-plane --certificate-key <key>
#
# Worker:
#   sudo ./4-join-k8s.sh <LB>:6443 --token <token> \
#     --discovery-token-ca-cert-hash sha256:<hash>

set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

show_join_commands() {
    local -a common=()
    local cert=""
    local i=0
    local -a args=("$@")
    while [[ "$i" -lt ${#args[@]} ]]; do
        case "${args[$i]}" in
            --control-plane) ;;
            --certificate-key)
                i=$((i + 1))
                cert="${args[$i]:-}"
                ;;
            *)
                common+=("${args[$i]}")
                ;;
        esac
        i=$((i + 1))
    done
    if [[ ${#common[@]} -eq 0 ]]; then
        common=("<LB>:6443" "--token" "<token>" "--discovery-token-ca-cert-hash" "sha256:<hash>")
    fi
    [[ -n "$cert" ]] || cert="<certificate-key>"
    printf '\nMaster join:\n'
    printf 'sudo ./4-join-k8s.sh'
    printf ' %q' "${common[@]}"
    printf ' --control-plane --certificate-key %q\n' "$cert"
    printf '\nWorker join:\n'
    printf 'sudo ./4-join-k8s.sh'
    printf ' %q' "${common[@]}"
    printf '\n\n'
}

if [[ "${EUID}" -ne 0 ]]; then
    echo "Run as root: sudo ./4-join-k8s.sh <join arguments>"
    show_join_commands "$@"
    exit 1
fi

if [[ $# -lt 1 ]]; then
    show_join_commands
    exit 0
fi

show_join_commands "$@"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NODE_NAME="$(hostname -s)"
ARGS=" $* "

case "$NODE_NAME" in
    master-*|*-master|*-master-*)
        if [[ "$ARGS" != *" --control-plane "* || "$ARGS" != *" --certificate-key "* ]]; then
            echo "Host ${NODE_NAME} is a control plane. Use the master join command above."
            exit 1
        fi
        ;;
    worker-*|*-worker|*-worker-*)
        if [[ "$ARGS" == *" --control-plane "* || "$ARGS" == *" --certificate-key "* ]]; then
            echo "Host ${NODE_NAME} is a worker. Use the worker join command above."
            exit 1
        fi
        ;;
esac

echo "Removing old kubelet certificates on ${NODE_NAME}"
[[ -f "${SCRIPT_DIR}/reset-k8s.sh" ]] || {
    echo "Missing ${SCRIPT_DIR}/reset-k8s.sh"
    exit 1
}
bash "${SCRIPT_DIR}/reset-k8s.sh" --local
systemctl enable kubelet

echo "Joining ${NODE_NAME}"
kubeadm join "$@"
