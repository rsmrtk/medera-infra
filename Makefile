# Medera infrastructure on local k3d. Every target needs ENV=staging or ENV=prod.
# Each step is a separate line, so the first error stops make.
export ENV
STATE := $(HOME)/.config/medera/$(ENV)

.PHONY: help shared bootstrap platform up down purge shared-down ca-purge check test test-app test-alert \
	test-gitops test-db-loss backup-test dr-drill telegram argocd-password grafana-password medera-password

help:
	@echo "Usage: make <target> ENV=staging|prod"
	@echo "up               CA, DNS and edge proxy, cluster, platform, application"
	@echo "down             delete the cluster of this environment (data is lost, local keys stay)"
	@echo "purge            down, then delete the local OpenBao keys and passwords of this environment"
	@echo "shared-down      stop dnsmasq and the edge proxy used by both environments"
	@echo "ca-purge         remove the shared root CA from the keychain and disk"
	@echo "check            static checks from medera-workflow"
	@echo "test             live cluster: NetworkPolicy, ingress with TLS, admission policies, platform, image signatures"
	@echo "test-app         REST and browser tests of the application"
	@echo "test-gitops      a Git change reaches the cluster through Argo CD and is reverted (two commits in medera-envs)"
	@echo "test-alert       artificial backend failure must fire a page alert (downtime 10-15 min)"
	@echo "test-db-loss     the DB disappears while the backend starts: the backend must recover by itself (downtime about 5 min)"
	@echo "backup-test      DB restore test with PITR (RTO/RPO) and a Velero volume backup and restore"
	@echo "dr-drill         loss of the primary DB pod and of the data volume, measures RTO and RPO (downtime about 15 min)"
	@echo "telegram         store the alert bot token and chat id in OpenBao (prod only)"
	@echo "argocd-password, grafana-password, medera-password   copy the password to the clipboard, never printed"

shared:
	./scripts/ca-init.sh
	./scripts/dns-up.sh
	./scripts/edge-up.sh

bootstrap: shared
	./scripts/cluster-up.sh

platform:
	./scripts/platform-up.sh

up: bootstrap platform

down:
	./scripts/cluster-down.sh

purge: down
	rm -rf "$(STATE)"

shared-down:
	./scripts/shared-down.sh

ca-purge:
	./scripts/ca-purge.sh

check:
	../medera-workflow/scripts/check.sh .

test:
	./scripts/test-netpol.sh
	./scripts/test-ingress.sh
	./scripts/test-policy.sh
	./scripts/test-platform.sh
	./scripts/test-supply-chain.sh

test-app:
	./scripts/test-app.sh
	./scripts/test-ui.sh

test-gitops:
	./scripts/test-gitops.sh

test-alert:
	./scripts/test-alert.sh

test-db-loss:
	./scripts/test-db-loss.sh

backup-test:
	./scripts/backup-test.sh
	./scripts/test-velero.sh

dr-drill:
	./scripts/dr-drill.sh

telegram:
	./scripts/telegram-set.sh

argocd-password:
	@pbcopy < "$(STATE)/argocd-ops.pass" && echo "Argo CD password is in the clipboard, login: ops"

grafana-password:
	@./scripts/copy-password.sh monitoring grafana-admin

medera-password:
	@./scripts/copy-password.sh medera medera-app
