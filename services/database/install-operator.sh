helm repo add cnpg https://cloudnative-pg.github.io/charts
helm repo update cnpg
helm upgrade \
    --namespace cnpg-system \
    --create-namespace \
    --install cnpg cnpg/cloudnative-pg \
    --version 0.29.1
