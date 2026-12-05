# Deploy the app to GKE. See README "Deploying to GKE".
#   make up       = infra + build + deploy
#   make verify   = curl the public URL until it shows Bitcoin
#   make destroy  = remove the app, then the main Terraform stack

SHELL := /bin/bash
.SHELLFLAGS := -euo pipefail -c
.NOTPARALLEL:

TF_BOOTSTRAP := infra/bootstrap
TF_MAIN      := infra/main
CHART        := deploy/helm/currencies
RELEASE      := currencies
NAMESPACE    := currencies
TAG          ?= $(shell git rev-parse --short HEAD)

# Reads infra/main's outputs once; `out NAME` prints one value, or nothing and
# an error if it is missing (the chart's `required` checks then stop helm).
tf_outputs = tf_json=$$(terraform -chdir=$(TF_MAIN) output -json); \
  out() { jq -r --arg k "$$1" '.[$$k].value // error("missing terraform output: \($$k)")' <<<"$$tf_json"; }

# Points kubectl and helm at the cluster through its DNS-based endpoint.
get_credentials = gcloud container clusters get-credentials "$$(out cluster_name)" \
  --location "$$(out cluster_location)" --project "$$(out project_id)" --dns-endpoint

.PHONY: up tools infra build deploy verify destroy

up: infra build deploy

tools:
	@for t in terraform gcloud docker helm kubectl jq gke-gcloud-auth-plugin; do \
	  command -v $$t >/dev/null || { echo "missing tool: $$t" >&2; exit 1; }; \
	done

infra: tools
	terraform -chdir=$(TF_BOOTSTRAP) init
	terraform -chdir=$(TF_BOOTSTRAP) apply
	terraform -chdir=$(TF_MAIN) init
	terraform -chdir=$(TF_MAIN) apply

build: tools
	@# The tag names a commit, so uncommitted changes would overwrite that commit's image.
	@# infra/ is outside the build context (.dockerignore), and CI's terraform init
	@# rewrites its lock file.
	@dirty=$$(git status --porcelain --untracked-files=no -- . ':!infra'); \
	if [ "$(TAG)" = "$$(git rev-parse --short HEAD)" ] && [ -n "$$dirty" ]; then \
	  printf 'build: uncommitted changes; commit them or set TAG\n%s\n' "$$dirty" >&2; exit 1; fi
	@# Records each pushed image as tag@digest in .build/<name>.ref. deploy.yml
	@# scans that digest, and `make deploy` deploys it, so a moved tag or a
	@# rebuild cannot swap the image between the scan and the rollout.
	$(tf_outputs); repo=$$(out artifact_repo); \
	gcloud auth configure-docker us-central1-docker.pkg.dev --quiet; \
	mkdir -p .build; \
	for img in app:runner migrate:migrator; do name=$${img%%:*}; \
	  docker buildx build --platform linux/amd64 --target "$${img#*:}" -t "$$repo/$$name:$(TAG)" \
	    --metadata-file ".build/$$name.json" --push .; \
	  digest=$$(jq -er '."containerimage.digest"' ".build/$$name.json"); \
	  echo "$$repo/$$name:$(TAG)@$$digest" | tee ".build/$$name.ref"; \
	done

deploy: tools
	$(tf_outputs); repo=$$(out artifact_repo); \
	$(get_credentials); \
	crd=secretproviderclasses.secrets-store.csi.x-k8s.io; \
	for i in $$(seq 1 60); do kubectl get crd "$$crd" >/dev/null 2>&1 && break; \
	  echo "waiting for the Secret Manager add-on CRD on a new cluster ($$i/60)"; sleep 10; done; \
	kubectl wait --for=condition=Established "crd/$$crd" --timeout=60s; \
	ref() { f=".build/$$1.ref"; \
	  if [ -f "$$f" ] && grep -q ":$(TAG)@sha256:" "$$f"; then cat "$$f"; return; fi; \
	  d=$$(gcloud artifacts docker images describe "$$repo/$$1:$(TAG)" --format='value(image_summary.digest)'); \
	  [ -n "$$d" ] || { echo "deploy: no image $$repo/$$1:$(TAG)" >&2; return 1; }; \
	  echo "$$repo/$$1:$(TAG)@$$d"; }; \
	app_ref=$$(ref app); migrate_ref=$$(ref migrate); \
	echo "deploying $$app_ref and $$migrate_ref"; \
	helm upgrade --install $(RELEASE) $(CHART) \
	  --namespace $(NAMESPACE) --create-namespace \
	  --wait --timeout 10m --rollback-on-failure \
	  --set-string image.app="$$app_ref" \
	  --set-string image.migrate="$$migrate_ref" \
	  --set-string appVersion="$(TAG)" \
	  --set-string gsaEmail="$$(out app_gsa_email)" \
	  --set-string cloudsqlConnectionName="$$(out cloudsql_connection_name)" \
	  --set-string dbUrlSecret="$$(out db_url_secret)" \
	  --set-string staticIpName="$$(out static_ip_name)" \
	  --set-string hostname="$$(out hostname)" \
	  --set-string certmapName="$$(out certmap_name)" \
	  --set-string psaCidr="$$(out psa_cidr)"

# The load balancer and the managed certificate can take 10-20 minutes to come
# up after the first deploy, so this retries for up to 30 minutes.
verify: tools
	$(tf_outputs); url="https://$$(out hostname)"; \
	for i in $$(seq 1 120); do \
	  body=$$(curl -fsS --max-time 10 "$$url" || true); \
	  if grep -q Bitcoin <<<"$$body"; then echo "OK: $$url shows Bitcoin"; exit 0; fi; \
	  echo "waiting for $$url ($$i/120)"; sleep 15; \
	done; \
	echo "FAILED: $$url does not show Bitcoin" >&2; exit 1

# Deleting the namespace waits for the Gateway and NEG finalizers, so the load
# balancer and NEGs are gone before Terraform deletes the IP, cert map and VPC.
# The bootstrap state bucket is kept.
destroy: tools
	$(tf_outputs); $(get_credentials); \
	helm uninstall $(RELEASE) --namespace $(NAMESPACE) --ignore-not-found --wait; \
	kubectl delete namespace $(NAMESPACE) --ignore-not-found --wait --timeout 15m; \
	terraform -chdir=$(TF_MAIN) destroy
