#!/bin/bash

# Fetch the admin password from 1Password CLI
POSTGRES_PASSWORD=$(op read op://vandelay/psql/password)

# admin login for the CloudNativePG cluster (must be basic-auth type)
kubectl create secret generic postgres-admin \
  --namespace="postgres" \
  --type=kubernetes.io/basic-auth \
  --from-literal=username="postgres" \
  --from-literal=password="$POSTGRES_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -
