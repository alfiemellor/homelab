# OCI k3s snapshot restore runbook

The OCI server (`oci-k3s-server`, embedded etcd via `--cluster-init`) takes
snapshots on the k3s default schedule (every 12h, keeping the newest 5). They
are written to `/mnt/k3s-snapshots`, an NFS automount of `apps/k3s-oci-snapshots`
on TrueNAS (`100.121.50.68`, over the tailnet). If the share can't be mounted
the snapshot fails (see `journalctl -u k3s`) rather than falling back to local
disk. Set up by `ansible/playbooks/oci-k3s-snapshots.yaml` (running node) and
`terraform/modules/instance/templates/user_data.sh` (first boot).

## One-off prerequisites (TrueNAS)

1. Create the dataset `vol1/apps/k3s-oci-snapshots`.
2. Export it over NFS to the OCI server's tailnet IP only (same as the
   `longhorn-oci` dataset), with Maproot User `root` so k3s can write to it;
   the Tailscale policy already lets `tag:oci` reach TrueNAS on `tcp:2049`. A
   rebuilt server can get a new tailnet IP; update the export after a
   `terraform apply -replace`.
3. Keep it on TrueNAS only: snapshots hold every cluster Secret in plain text.
   Check that no Cloud Sync task covers it, including one whose source is the
   parent `/mnt/vol1/apps`; if one does, exclude `k3s-oci-snapshots` from it.

## The server token must be stored separately

A snapshot restores only if you also have the **server token**. k3s encrypts the
bootstrap data in the snapshot with it, and a restored node rejects joins without
the original. The token is Terraform's `random_string.k3s_token` (also in
`/var/lib/rancher/k3s/server/token` on the server). **Store it in 1Password**
(for example item `oci-k3s-server-token`) and never on the same disk or share as
the snapshots. Read it from Terraform Cloud state or the server and save it
there once.

## Restore

**Copy the snapshot off the share first.** A rebuilt `oci-k3s-server` mounts
the same share and its snapshots of the new, empty cluster share the
`etcd-snapshot-oci-k3s-server-` prefix, so k3s retention deletes one good
snapshot every 12h until none are left. Before rebuilding, copy the snapshot
you want (or the whole dataset) to another directory on TrueNAS, and restore
from that copy.

1. Build the server with the same k3s version as `terraform/k3s-version.yaml`:
   a rebuilt `oci-k3s-server` for a real recovery, or the drill VM below. Stop
   k3s if running: `sudo systemctl stop k3s`.
2. Copy the snapshot onto the server's local disk, e.g.
   `/root/etcd-snapshot-<node>-<timestamp>`.
3. Reset from the snapshot with the token from 1Password:

   ```sh
   sudo k3s server \
     --cluster-reset \
     --cluster-reset-restore-path=/root/<snapshot> \
     --token=<token from 1Password>
   ```

4. When it prints that the reset is done, `sudo systemctl start k3s`. On a
   drill VM, add the same `--disable traefik --disable servicelb` flags
   `user_data.sh` uses.
5. Check `kubectl get nodes,pv,pvc -A` shows the objects and volume bindings.
   Real recovery: re-join the worker(s) (`sudo systemctl restart k3s-agent`)
   and repoint the `oci-cluster` ArgoCD secret/Tailscale egress at the new node
   if its IP changed.
   Workers keep the old private IP in `K3S_URL` (user_data changes never reach
   them), so if the server's private IP changed, update it before the restart:

   ```sh
   ansible -i inventory.oci.yaml oci-k3s-worker-1 -b -m lineinfile -a \
     "path=/etc/systemd/system/k3s-agent.service.env regexp=^K3S_URL= line=K3S_URL='https://<new private IP>:6443'"
   ```

## Throwaway-cluster drill

The restored etcd is the whole production cluster, credentials included. Once
k3s starts, external-dns (which owns the live `mellor.dev` records), the
Tailscale operator, cert-manager and Longhorn (with the shared TrueNAS backup
target) run on the drill node and act on production.

- Run the drill on a VM with no route to the internet, the tailnet or TrueNAS
  (for example a local VM on a host-only network, reached by its console),
  never on OCI or the tailnet.
- Install k3s and copy the snapshot onto it while it still has network, then
  cut it off before step 3 and keep it cut off until the VM is deleted.
- Don't mount the snapshot share or add `etcd-snapshots.yaml` on it.
- Delete the VM when done.

Do not run the drill against the live `oci-k3s-server`: `--cluster-reset`
wipes its etcd.
