# OCI k3s snapshot restore runbook

The OCI server (`oci-k3s-server`, embedded etcd via `--cluster-init`) takes a
snapshot every 12h and keeps 14. They are written to `/mnt/k3s-snapshots`, an NFS
mount of `apps/k3s-oci-snapshots` on TrueNAS (`100.121.50.68`, over the
tailnet), which Cloud Sync copies on to Google Drive. Set up by
`ansible/playbooks/oci-k3s-snapshots.yaml` (running node) and
`terraform/modules/instance/templates/user_data.sh` (first boot).

## One-off prerequisites (TrueNAS)

1. Create the dataset `vol1/apps/k3s-oci-snapshots`.
2. Export it over NFS to the OCI server's tailnet IP only (same as the
   `longhorn-oci` dataset); the Tailscale policy already lets `tag:oci` reach
   TrueNAS on `tcp:2049`.
3. Add it to the Cloud Sync task that covers `longhorn-oci`.

## The server token must be stored separately

A snapshot restores only if you also have the **server token**. k3s encrypts the
bootstrap data in the snapshot with it, and a restored node rejects joins without
the original. The token is Terraform's `random_string.k3s_token` (also in
`/var/lib/rancher/k3s/server/token` on the server). **Store it in 1Password**
(for example item `oci-k3s-server-token`) and never on the same disk or share as
the snapshots. Read it from Terraform Cloud state or the server and save it there once.

## Restore (also the throwaway-cluster drill)

1. Build a server (a throwaway OCI/VM node, or a rebuilt `oci-k3s-server`) with
   the same k3s version as `terraform/k3s-version.yaml`. Stop k3s if running:
   `sudo systemctl stop k3s`.
2. Get a snapshot onto it from the TrueNAS share (mount it, or copy from Google
   Drive), e.g. `/mnt/k3s-snapshots/etcd-snapshot-<node>-<timestamp>`.
3. Reset from the snapshot with the token from 1Password:

   ```sh
   sudo k3s server \
     --cluster-reset \
     --cluster-reset-restore-path=/mnt/k3s-snapshots/<snapshot> \
     --token=<token from 1Password>
   ```

4. When it prints that the reset is done, `sudo systemctl start k3s`. On a drill
   node, add the same `--disable traefik --disable servicelb` flags `user_data.sh` uses.
5. Check `kubectl get nodes,pv,pvc -A` shows the objects and volume bindings.
   Real recovery: re-join the worker(s) (`sudo systemctl restart k3s-agent`) and
   repoint the `oci-cluster` ArgoCD secret/Tailscale egress at the new node if its IP changed.

Do not run the drill against the live `oci-k3s-server`: `--cluster-reset` wipes its etcd.
