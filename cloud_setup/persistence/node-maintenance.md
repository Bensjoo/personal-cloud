# Node maintenance with Longhorn
How to take a worker down for planned work (OS updates, k3s upgrades, hardware) without Longhorn getting into trouble.

## How it behaves
Longhorn runs on the three workers (`george`, `elaine`, `jerry`). `art` has the control-plane taint, so it holds no replicas. Every volume has 3 replicas, at most one per node (`replica-soft-anti-affinity=false`).

With one worker out:
- **Drain:** each pod with a Longhorn volume stops, its volume detaches and reattaches on another node, and the pod starts there. Expect 1-2 min downtime for each stateful app. Single-instance apps (postgres, prometheus, grafana, jellyfin, ...) always blip; Longhorn can't avoid that.
- **Drain looks stuck:** Longhorn's instance-manager PDBs hold the drain until no volume would lose its last healthy replica. That's Longhorn protecting data, not a hang.
- **While out:** every volume is `degraded`, with 2 of 3 replicas. Reads and writes still work. Nothing rebuilds, because there's no 4th storage node.
- **After return:** the returning node's replicas have to catch up. **Until every volume is `healthy` again, the cluster can't safely lose another node.** Taking a second node down early leaves some volumes on a single replica.

## Rules
1. One node at a time. Never start on a node while another is cordoned or volumes are still rebuilding.
2. Planned maintenance only uses `kubectl drain`, never just pulling power.
3. Hours to a day out is fine. During that window everything relies on 2 copies, so avoid risky work on the other nodes.

## Playbook
Run from the laptop.

**1. Preflight.** All nodes are `Ready` and none is `SchedulingDisabled`, and no attached volume is unhealthy (the second command prints nothing):
```bash
kubectl get nodes
kubectl -n longhorn-system get volumes.longhorn.io --no-headers \
  -o custom-columns=NAME:.metadata.name,STATE:.status.state,ROBUSTNESS:.status.robustness,PVC:.status.kubernetesStatus.pvcName \
  | awk '$2=="attached" && $3!="healthy"'
```

**2. Drain:**
```bash
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data --timeout=15m
```
If it times out, look at what's left (`kubectl get pods -A -o wide --field-selector spec.nodeName=<node>`) and at the PDBs (`kubectl get pdb -A`) before forcing anything.

If only the node's `instance-manager` is left and its PDB stays at 0 allowed disruptions, the longhorn-manager logs say why (`removing <node> PDB is blocked: some volumes are still attached InstanceEngines ...`). When the engines it names actually run on another node, they're dead leftovers. Longhorn lists them as orphans; deleting those unblocks the drain:
```bash
kubectl -n longhorn-system get orphans.longhorn.io -o custom-columns=N:.metadata.name,TYPE:.spec.orphanType,NODE:.spec.nodeID
kubectl -n longhorn-system delete orphans.longhorn.io <engine-instance orphans on this node>
```

**3. Do the work.** Reboot, upgrade, etc.

**4. Return:** uncordon, then wait until no attached volume is unhealthy before touching the next node:
```bash
kubectl uncordon <node>
while kubectl -n longhorn-system get volumes.longhorn.io --no-headers \
  -o custom-columns=N:.metadata.name,S:.status.state,R:.status.robustness \
  | awk '$2=="attached" && $3!="healthy"' | grep -q .; do
  date +%T; sleep 30
done; echo "all attached volumes healthy"
```

### Art (control plane)
Art holds no Longhorn replicas, so there's no rebuild and no 30 min clock. What it does hold is the API: k3s runs a single server on SQLite, so while art is off there's no `kubectl`, no scheduling, and the `*.vandelay` UIs are down (the DNS record points at art).
1. Preflight as above.
2. `kubectl drain art --ignore-daemonsets --delete-emptydir-data`. It moves CoreDNS, Traefik, metrics-server and local-path-provisioner to a worker, so cluster DNS and ingress keep running while art is off. Don't skip this: with CoreDNS down, apps can't resolve services like `postgres-rw`.
3. Optional backup on art, before powering off:
   ```bash
   sudo systemctl stop k3s
   sudo tar czf ~/k3s-server-$(date +%F).tgz /var/lib/rancher/k3s/server/db /var/lib/rancher/k3s/server/token /var/lib/rancher/k3s/server/tls
   ```
   Copy it off the node and keep it out of the repo (cluster secrets).
4. Power off, do the work. Running pods keep serving and attached volumes keep working.
5. When art is back the workers reconnect on their own. `kubectl uncordon art`, then wait for everything to be `Running`: controllers that lost the API (CNPG operator, Longhorn csi-provisioner, kube-state-metrics) crash-loop meanwhile and recover within a few minutes of backoff. The kube-system pods stay on the worker, which is fine.

## Gotchas
- **Detached volumes don't rebuild.** A volume no pod uses (e.g. `ollama-models`) stays `degraded` after a node returns, and catches up the next time it's attached. That's why the checks above only count attached volumes. Longhorn's `offline-replica-rebuilding` setting would rebuild them while detached.
- **MinIO:** 4 servers on 3 nodes, so one node runs 2. A planned drain is fine because the pods move. An unplanned loss of the node running 2 takes MinIO below its drive quorum until they reschedule. Nothing depends on MinIO right now.
- **Network blips leave debris.** Unplugging the switch or a node's cable fails replicas everywhere, restarts pods that lose the API, and can leave ghost engine processes (see Drain) or a rebuild that finishes copying but never turns `healthy`. Wait for all-healthy after any network change, same as after a node returns. Old replica data shows up as `replica` orphans afterwards; `kubectl -n longhorn-system delete orphans.longhorn.io --all` reclaims the disk space once everything is healthy.
- **Link drops while working in the rack.** The links were stable untouched (0 drops in 7 days on the old switch, 0 in 16 h on the new one), but 22 drops across all four nodes while cables were being handled for george. Plugging one cable nudges its neighbours. Before uncordoning, wait for 5 minutes without drops: `increase(node_network_carrier_changes_total{device=~"en.*"}[5m])` should be 0 for every node. Seat the plugs until the latch clicks and keep the switch from sliding on the shelf.
- **The MinIO operator spins a core after any API outage.** When it loses its leader lease (switch swap, art powered off) it stops its controller but doesn't exit, and burns a full core until restarted (seen on george, elaine and jerry; ~70°C CPU). Spot it with the top-pods-by-CPU query on the node; fix with `kubectl -n minio-operator delete pod <stuck pod>`, or scale the operator to 0 while MinIO is unused.
- **Unplanned outages** (crash, power) are a different story: with `node-down-pod-deletion-policy=do-nothing`, pods with volumes stay stuck on the dead node until it returns or they're force-deleted. See "Possible improvements".

## Test drain log
**2026-11-28, jerry**: drained, then powered off ~1.5 h for hardware work.

| Step | Result |
|---|---|
| Drain | 3m14s. Longhorn's instance-manager PDB held it until the last volume (postgres) detached |
| App downtime | minio ~30s, grafana ~1m, postgres ~3.5m, airflow ~4m. All recovered without help |
| While out | 25 attached volumes `degraded`, no errors |
| After 30 min | Longhorn **deleted** jerry's failed replicas (`staleReplicaTimeout: 30` in the `longhorn` StorageClass) |
| Return | Full rebuild to jerry (~110 GB): 23/25 volumes healthy in ~6 min, all healthy after **16.6 min**. Last were media (60 GB) and prometheus (29 GB) |

**2026-11-28, elaine** (after the switch to 2.5G): drained, then powered off ~25 min for the same hardware work.

| Step | Result |
|---|---|
| Drain | ~6 min. Postgres's 3 min shutdown, then stuck on two ghost engines left over from the switch swap until their orphans were deleted (see Drain above) |
| While out | 25 attached volumes `degraded`, no errors |
| Return | Replicas kept (back just inside the 30 min). ~73 GB received at up to 2.15 Gbit/s, most of it media, which still needed a full copy after an earlier rebuild got stuck. All healthy after **5.1 min** |

**2026-11-29, george**: drained, then powered off ~15 min for the same hardware work.

| Step | Result |
|---|---|
| Drain | 34 s. No Postgres on george, so nothing to wait for |
| Return | Uncordoned after 5 min without link drops (see Gotchas). 23 of 25 replicas reused, ~53 GB received at up to 2.44 Gbit/s. All healthy after **4.1 min** |

**2026-11-29, art**: drained in 12 s, powered off ~15 min. Every volume stayed `healthy`, no rebuild. The API was down for the whole window; three controllers crash-looped and recovered on their own within ~2 min of art's return.

Takeaways:
- Postgres sets the drain time: CNPG's smart shutdown waits up to 3 min for clients to disconnect. `smartShutdownTimeout` in `cluster.yaml` shortens it.
- An outage over 30 min means a full rebuild. Raising `staleReplicaTimeout` to cover the longest planned outage (e.g. 1440 = a day) would turn that into a delta sync. It needs a custom StorageClass, plus patching existing volumes.
- Rebuilds are network-bound: the receiving node held ~985 Mbit/s, the gigabit switch's line rate, for the whole rebuild. The nodes have 2.5GbE NICs, so we switched to a UniFi Flex Mini 2.5G (`USW-Flex-2.5G-5`, ~$49). Elaine's and george's rebuilds afterwards ran at 2.1-2.4 Gbit/s: ~13-14 GB/min against jerry's ~6.6 GB/min, about 2x.

Write-up of the whole exercise: [node_maintenance_2026-Q4.md](node_maintenance_2026-Q4.md).

## Possible improvements
Not done. Listed in order of value for planned-only maintenance:
- A script wrapping the playbook (`drain` / `return <node>`)
- Longhorn settings in a `values.yaml` for [upgrade-longhorn.sh](upgrade-longhorn.sh): `nodeDownPodDeletionPolicy: delete-both-statefulset-and-deployment-pod` (crash safety), `rwxVolumeFastFailover: true` (media share)
- Simplify MinIO to a single server and drive, or drop it if it stays unused
- `art` as a 4th storage node, so volumes re-heal while a worker is out. Changing Longhorn's taint toleration needs every volume detached (a storage downtime window).
