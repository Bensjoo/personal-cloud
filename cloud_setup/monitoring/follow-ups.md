# Monitoring follow-ups

## Prometheus storage growth (noted 2026-11-28)
- TSDB is at ~22 GB after ~51 days, growing ~0.4 GB/day. `retentionSize: 25GB` will kick in within about a week, so actual retention ends up around ~55 days instead of the 90d target.
- Active series grew 137k -> 168k in one week. Find out which jobs/labels drive it (`topk(10, count by (__name__) ({__name__=~".+"}))`, the TSDB status page at `/tsdb-status`), then drop or relabel the noisy ones.
- Done (2026-11-28): retention 60d with a 50GB cap on a 60Gi volume, so growth is bounded at ~50GB whatever the series count does. Resized online: patch the PVC, `install-upgrade.sh`, then `kubectl -n monitoring delete sts prometheus-kube-prometheus-stack-prometheus --cascade=orphan` so the operator recreates it with the new size.
- Longhorn reports the volume as ~29 GB: it keeps blocks Prometheus has already deleted, which also makes replica rebuilds bigger. A Longhorn `filesystem-trim` recurring job would reclaim them.
