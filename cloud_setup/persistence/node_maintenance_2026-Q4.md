# Taking a node down without the drama - 2026 Q4
The [thermals & power project](../../hardware/thermals_power/thermals_power_2026-Q4.md) means pulling workers out one at a time for hardware experiments. Every time I'd done that before, Longhorn felt shaky: drains that never finished, apps that didn't come back. So before touching more hardware, I wanted to know why.

<p align="center">
    <img src="../../hardware/images/nvme_cool.png" width="60%"/>
</p>

## It wasn't really Longhorn
My suspects were overallocated nodes, not using the master for storage, or pulling nodes out too fast. The cluster says otherwise. There's plenty of disk and CPU, and with one worker out Longhorn just runs each volume on 2 of its 3 replicas. What made drains feel broken was everything around it:
- **A stuck PodDisruptionBudget.** The old Bitnami Postgres had been in `ImagePullBackOff` for 49 days (Bitnami pulled its images), and its PDB allowed zero disruptions, so `kubectl drain george` could never finish. Fixed by moving Postgres to [CloudNativePG](../../services/database/README.md).
- **No "wait until healthy" step.** After a node comes back, its replicas have to catch up. Taking the next node down before that leaves volumes on a single replica.
- **MinIO** runs 4 servers on 3 nodes, 2 of them on george. Fine for a planned drain (the pods move), but fragile if george dies. Nothing depends on MinIO, so it's parked.

The fix is mostly process, now written up as a runbook: [node-maintenance.md](node-maintenance.md).

## The test: jerry
I drained jerry with the runbook, then powered it off for its first hardware experiments: pulling the Wi-Fi/BT card and fitting an SSD heatsink. That came with its own surprise: the Ethernet port renamed itself and the node booted offline (see [the card notes](../../hardware/thermals_power/thermals_power_2026-Q4.md#wi-fi--bluetooth-card)).

| | |
|---|---|
| Drain | 3m14s, set by Postgres's 3-minute graceful shutdown |
| App downtime | 30s (MinIO) to ~4 min (Airflow, waiting on Postgres), all recovered on their own |
| While off (~1.5 h) | 25 volumes `degraded`, everything kept working |
| Back to healthy | **16.6 min** after uncordon |

## Insights
- **After 30 minutes, Longhorn deletes the absent node's replicas** (`staleReplicaTimeout: 30` in the StorageClass). A short reboot is a quick catch-up. Anything longer is a full ~110 GB rebuild.
- **Verified: the network is the bottleneck, and it runs at full line rate.** I knew the D-Link tops out at gigabit. The test shows that's exactly where rebuilds sit: jerry pulled 985 Mbit/s the whole time, with nothing else holding it back. The N100s already have 2.5GbE NICs, so a **UniFi Flex Mini 2.5G (`USW-Flex-2.5G-5`, ~$49)** is an easy upgrade for possibly 2x or more on rebuilds, and on every Longhorn write too, since writes go to 3 nodes. Ordering one. Watch out for the gigabit-only `USW-Flex-Mini` with the same name.
- **The heatsink already earns its keep.** The rebuild wrote 155 MB/s to jerry's SSD (3x the other workers), yet it ran 4-6°C cooler on average and peaked ~10°C below elaine. Numbers in the [thermals doc](../../hardware/thermals_power/thermals_power_2026-Q4.md#ssd-heatsink).
- **Prometheus was growing ~0.4 GB/day** toward its cap. It's now 60d / 50GB on a 60Gi volume, resized online. Details in [monitoring follow-ups](../monitoring/follow-ups.md).

## We switched
The UniFi Flex Mini 2.5G went in the same evening, replacing the D-Link. All four nodes now link at 2.5G.

Swapping a switch under a live cluster isn't free. Every node lost the network for a minute, so replicas failed everywhere and anything that lost the API restarted (CNPG operator, Airflow). It all came back on its own, except for two leftovers that surfaced later:
- **Media's rebuild finished copying but never turned healthy.** The engine lost track of it during the blip. It got rebuilt again when elaine went down and came back.
- **Elaine's drain hung on two ghost engines**: dead processes for volumes that really ran on george, still counted by elaine's instance-manager. Longhorn had already flagged them as orphans; deleting those let the drain finish. Now in the [runbook](node-maintenance.md#playbook).

Then the real test: elaine, same work as jerry (Wi-Fi card out and SSD heatsink on, `enp2s0` entry added first, so no offline boot this time). Its heatsink held the SSD under 51°C while it took 230 MB/s of rebuild writes ([thermals doc](../../hardware/thermals_power/thermals_power_2026-Q4.md#ssd-heatsink)).

Next day, george, then art.

| | jerry, gigabit D-Link | elaine, 2.5G | george, 2.5G |
|---|---|---|---|
| Drain | 3m14s | ~6 min (ghost engines) | 34 s |
| Peak receive | ~985 Mbit/s | 2.15 Gbit/s | 2.44 Gbit/s |
| Data | ~110 GB (full rebuild) | ~73 GB (mostly media) | ~53 GB |
| Throughput | ~6.6 GB/min | ~14 GB/min | ~13 GB/min |
| Back to healthy | 16.6 min | **5.1 min** | **4.1 min** |

About 2x the throughput, so the "2x or more" estimate holds. Elaine and george were also back inside the 30 minutes, so Longhorn kept most replicas; that's where the rest of the gap comes from.

George had its own lesson: handling its cables knocked the other nodes' links up and down (22 drops in 20 minutes, against zero in the 16 hours before). The new rule is 5 quiet minutes before uncordoning. Art was the easy one: no Longhorn data, so a 12 s drain, ~15 min without the API, and nothing to rebuild. Its drain also moved CoreDNS and Traefik onto a worker, where they now stay.

One repeat offender: the MinIO operator. Every API outage (the switch swap, art powering off) left a copy that lost its leader lease spinning a full core, the cause of george's and jerry's hot CPUs afterwards. It's in the runbook now.

## Next
The rollout is done: all four nodes have the Wi-Fi card out, an SSD heatsink on and a 2.5G link. Left over:
- Clean up the replica orphans the rebuilds left on george and jerry
- Decide on MinIO: scale the operator to 0, simplify, or drop it
- Maybe: a longer `staleReplicaTimeout`, and Longhorn settings in git
