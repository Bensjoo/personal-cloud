# cluster-based Postgres setup
One shared Postgres for the cluster, each app gets its own database + user (airflow, noco, ..).

Runs on [CloudNativePG](https://cloudnative-pg.io/) using the upstream-based `ghcr.io/cloudnative-pg/postgresql` images, storage on a longhorn volume.
Previously ran the bitnami chart, but bitnami pulled their versioned images from docker hub in 2025 (moved to the unmaintained `bitnamilegacy`).

Apps connect to `postgres-rw.postgres.svc.cluster.local:5432`.

## Setup / install
```bash
# 1. namespace
kubectl apply -f services/database/namespace.yaml

# 2. secret (postgres-admin)
bash services/database/create_secret.sh

# 3. operator
bash services/database/install-operator.sh

# 4. cluster
kubectl apply -f services/database/cluster.yaml
kubectl -n postgres get cluster postgres  # wait for "Cluster in healthy state"
```

## History
Migrated from the bitnami chart on 2026-11-28 with a one-time `bootstrap.initdb.import` (monolith: all databases & roles) from the old release. That part of `cluster.yaml` is gone now, as bootstrap only runs when a cluster is first created. A fresh `cluster.yaml` apply starts empty, so restore from a dump instead.

## Verify / Managing dbs & users
to verify, we will connect using port-forwarding
make sure to have `psql` cli installed to connect (`mise install`, version matches the db)

```bash
# 1. port-forward to the primary
kubectl -n postgres port-forward svc/postgres-rw 5432:5432

# 2. run verification script, cleans up the db and the user after
bash services/database/verification/verify.sh --cleanup
```
