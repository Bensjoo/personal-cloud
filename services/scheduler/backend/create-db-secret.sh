NS=scheduler
SCHEDULER_DB="airflow"
SCHEDULER_USER="scheduler"
SCHEDULER_PW=$(op read op://vandelay/psql/scheduler/password)
PORT=5432
HOST=postgres-rw.postgres.svc.cluster.local
# dry-run | apply so re-running updates an existing secret instead of failing
kubectl create secret generic metadata-db \
    --from-literal=connection=postgresql://$SCHEDULER_USER:$SCHEDULER_PW@$HOST:$PORT/$SCHEDULER_DB \
    --namespace $NS \
    --dry-run=client -o yaml | kubectl apply -f -
