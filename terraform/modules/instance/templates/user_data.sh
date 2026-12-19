#!/bin/bash

iptables -P INPUT ACCEPT
iptables -P FORWARD ACCEPT
iptables -P OUTPUT ACCEPT
iptables -t nat -F
iptables -t mangle -F
iptables -F
iptables -X

# Block pods from the metadata service (which serves this script, and so the
# k3s token) before k3s exists to run any. These mirror
# ansible/playbooks/block-pod-imds.yaml rule for rule, comments included, so a
# later run of the play sees them as present; keep the two identical. Inserted
# in the play's order so the DNS ACCEPTs end up above the DROP.
iptables -t raw -I PREROUTING -s 10.42.0.0/16 -d 169.254.169.254 -j DROP -m comment --comment "Block pods from OCI IMDS (playbooks/block-pod-imds.yaml)"
for proto in udp tcp; do
    iptables -t raw -I PREROUTING -s 10.42.0.0/16 -d 169.254.169.254 -p "$proto" --dport 53 -j ACCEPT -m comment --comment "Allow pod DNS to OCI VCN resolver (playbooks/block-pod-imds.yaml)"
done

# Persists the raw rules above too, so they come back on every boot.
netfilter-persistent save

# Join the tailnet before anything else. The security list only allows
# Tailscale in from the internet, so this is the only way to reach the node.
curl -fsSL https://tailscale.com/install.sh | sh
until tailscale up --auth-key="${tailscale_auth_key}" --hostname="$HOSTNAME" --advertise-tags=tag:oci; do
    echo 'tailscale did not come up, retrying in 5 seconds...'
    sleep 5
done
TAILSCALE_IP=$(tailscale ip -4)
TAILSCALE_FQDN=$(tailscale status --json | python3 -c 'import json, sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))')

if [[ "$HOSTNAME" =~ "oci-k3s-server" ]]; then
    SERVER_PRIVATE_IP=$(hostname -I | awk '{print $1}')
    echo "Starting k3s server, node IP: $SERVER_PRIVATE_IP, tailnet IP: $TAILSCALE_IP"

    # Scheduled etcd snapshots go to TrueNAS over NFS so they survive losing
    # this disk. Keep in step with ansible/playbooks/oci-k3s-snapshots.yaml.
    # nofail: a TrueNAS outage must not stop the node booting. The automount
    # means snapshots only ever reach the share or fail, never local disk.
    apt-get install -y nfs-common
    mkdir -p /mnt/k3s-snapshots /etc/rancher/k3s/config.yaml.d
    echo '100.121.50.68:/mnt/vol1/apps/k3s-oci-snapshots /mnt/k3s-snapshots nfs nfsvers=4,_netdev,nofail,x-systemd.automount,x-systemd.requires=tailscaled.service 0 0' >> /etc/fstab
    systemctl daemon-reload
    systemctl start "$(systemd-escape -p --suffix=automount /mnt/k3s-snapshots)"
    echo 'etcd-snapshot-dir: /mnt/k3s-snapshots' > /etc/rancher/k3s/config.yaml.d/etcd-snapshots.yaml

    curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="${k3s_version}" K3S_TOKEN="${token}" sh -s - server --node-ip=$SERVER_PRIVATE_IP --tls-san=$SERVER_PRIVATE_IP --tls-san=$TAILSCALE_IP --tls-san=$HOSTNAME --tls-san=$TAILSCALE_FQDN --cluster-init --disable traefik --disable servicelb

    # Wait for Kubernetes API to be available
    while ! kubectl get nodes; do sleep 5; done

    # Identity for the home cluster's ArgoCD to manage this cluster with, the
    # same objects `argocd cluster add` would create
    kubectl apply -f - <<'EOF'
apiVersion: v1
kind: ServiceAccount
metadata:
  name: argocd-manager
  namespace: kube-system
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: argocd-manager
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cluster-admin
subjects:
  - kind: ServiceAccount
    name: argocd-manager
    namespace: kube-system
---
apiVersion: v1
kind: Secret
metadata:
  name: argocd-manager-token
  namespace: kube-system
  annotations:
    kubernetes.io/service-account.name: argocd-manager
type: kubernetes.io/service-account-token
EOF
else
    echo "Starting k3s agent, server IP: ${k3s_server_private_ip}"
    until (curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="${k3s_version}" K3S_TOKEN="${token}" K3S_URL="https://${k3s_server_private_ip}:6443" sh -s); do
        echo 'k3s did not start, retrying in 2 seconds...'
        sleep 2
    done
fi
