# medera-infra

Infrastructure for Medera: two identical local clusters, `medera-staging` and `medera`, on k3d.

| | staging | prod |
|---|---|---|
| Application | https://medera.stage.rsmrtk-camp.online | https://medera.rsmrtk-camp.online |
| Grafana | https://medera.grafana.stage.rsmrtk-camp.online | https://medera.grafana.rsmrtk-camp.online |
| Argo CD | https://medera.argocd.stage.rsmrtk-camp.online | https://medera.argocd.rsmrtk-camp.online |
| Branch | `staging` | `master` |
| Sync | automatic, self-healing | manual |
| Alerts | visible in Alertmanager and Grafana, page no one | Telegram |

Everything else is the same: node count, resources, database replica, backups, policies, monitoring and SLOs. Each cluster has its own Argo CD, OpenBao, Grafana and backup storage, so a game day on staging cannot affect prod.

## Layout

- `cluster/`: k3d and Cilium configuration
- `platform/`: cert-manager, OpenBao, External Secrets, Garage, Envoy Gateway, Kyverno, MariaDB operator, Argo CD, monitoring, Velero
- `gitops/projects/`: Argo CD project limits, applied by the script and not by Argo CD
- `edge/`: SNI proxy that shares ports 80 and 443 between the clusters
- `scripts/`, `tests/`: bootstrap and live cluster tests

Files contain placeholders such as `@DOMAIN@`. Their values are in `medera-envs/<env>/env.sh`.

## Usage

Clone `medera`, `medera-envs`, `medera-infra` and `medera-workflow` into one directory.

```sh
make up ENV=staging
make test ENV=staging
make test-app ENV=staging
make help
```

`make up` refuses to run from the wrong branch: staging needs `staging`, prod needs `master`.

The addresses resolve only on the machine that runs the clusters. The certificates are signed by a local CA that can sign only `rsmrtk-camp.online` names.

## Limits of a local setup

Both clusters share one machine, one disk and one network, so this is not production availability. ADR-0001 and ADR-0007 in `medera-docs` list what is simulated and what replaces it in a cloud.
