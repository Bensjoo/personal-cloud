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

## Next
- Swap in the 2.5G switch, then rerun the drain to compare the numbers
- Pull the Wi-Fi cards and fit heatsinks on george and elaine, **one at a time**, waiting for all-healthy between them. Art holds no Longhorn data, but powering it off takes the API down
- Maybe: a longer `staleReplicaTimeout`, and Longhorn settings in git
