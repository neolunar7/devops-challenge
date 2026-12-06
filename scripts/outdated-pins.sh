#!/usr/bin/env bash
# Lists pins that Dependabot cannot bump and that are behind their latest
# upstream release. .github/workflows/pins.yml runs it weekly and keeps one
# issue open while anything is behind. README "Pinned dependencies" says how
# to bump each one.
#
#   scripts/outdated-pins.sh    prints "name pinned -> latest" lines; exit 1 if any
set -euo pipefail
cd "$(dirname "$0")/.."

gh_latest() { gh api "repos/$1/releases/latest" -q .tag_name; }
behind=0
check() { # NAME PINNED LATEST
  if [ -z "$3" ]; then echo "$1: could not read the latest version" >&2; behind=1
  elif [ "$2" != "$3" ]; then echo "$1 $2 -> $3"; behind=1; fi
}

check argo-cd-chart \
  "$(sed -nE 's#^ARGOCD_CHART := .*/argo-cd:([^@]+)@.*#\1#p' Makefile)" \
  "$(gh api 'repos/argoproj/argo-helm/releases?per_page=100' -q '[.[].tag_name | select(startswith("argo-cd-"))][0] | ltrimstr("argo-cd-")')"
check gke-module \
  "$(sed -nE 's/^ *# (v[0-9.]+), by commit.*/\1/p' infra/main/gke.tf)" \
  "$(gh_latest terraform-google-modules/terraform-google-kubernetes-engine)"
pnpm=$(jq -r '.packageManager | ltrimstr("pnpm@") | split("+")[0]' package.json)
check pnpm "$pnpm" \
  "$(curl -fsS https://registry.npmjs.org/-/package/pnpm/dist-tags | jq -r --arg m "latest-${pnpm%%.*}" '.[$m] // empty')"
check buildkit \
  "$(grep -hoE 'moby/buildkit:v[0-9.]+' .github/workflows/*.yml | sort -u | sed 's#.*:##')" \
  "$(gh_latest moby/buildkit)"
check gcloud \
  "$(sed -nE 's/^ *version: ([0-9]+\.[0-9]+\.[0-9]+)$/\1/p' .github/workflows/deploy.yml)" \
  "$(curl -fsS https://raw.githubusercontent.com/google-github-actions/setup-cloud-sdk/main/data/versions.json | jq -r '.[-1]')"
check terraform \
  "$(grep -hoE 'terraform_version: [0-9.]+' .github/workflows/*.yml | sort -u | cut -d' ' -f2)" \
  "$(curl -fsS https://checkpoint-api.hashicorp.com/v1/check/terraform | jq -r .current_version)"
check helm \
  "$(grep -hA3 'azure/setup-helm@' .github/workflows/*.yml | sed -nE 's/^ *version: (v[0-9.]+)$/\1/p' | sort -u)" \
  "$(gh_latest helm/helm)"
node=$(cat .nvmrc)
check node "$node" \
  "$(curl -fsS https://nodejs.org/dist/index.json | jq -r --arg m "v${node%%.*}." '[.[] | select(.version | startswith($m))][0].version | ltrimstr("v")')"

exit "$behind"
