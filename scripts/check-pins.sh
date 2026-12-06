#!/usr/bin/env bash
# Fails when a third-party artifact is referenced by a moving name (a tag,
# branch or version) instead of a commit SHA or content digest. README
# "Pinned dependencies" lists what this covers and the accepted exceptions.
#
#   scripts/check-pins.sh    lists each unpinned reference and exits 1, else 0
set -euo pipefail
cd "$(dirname "$0")/.."

S='[[:space:]]'
SHA='[0-9a-f]{40}'
DIGEST='@sha256:[0-9a-f]{64}'
bad=0
fail() { echo "unpinned: $1  $2"; bad=1; }

# Prints "file:line<TAB>value" for each tracked line matching REGEX, with the
# value taken from the first capture group of SED.
refs() { # REGEX SED PATHSPEC...
  local re=$1 sed=$2; shift 2
  git grep -nE "$re" -- "$@" | sed -E "s/^([^:]+:[0-9]+):$sed.*/\1	\2/" || true
}

# GitHub Actions: owner/repo@<commit>. Local actions (./) are part of the repo.
while IFS=$'\t' read -r at ref; do
  [[ $ref =~ ^\./ || $ref =~ @$SHA$ || $ref =~ ^docker://.+$DIGEST$ ]] || fail "$at" "$ref"
done < <(refs "^$S*-?$S*uses:" "$S*-?$S*uses:$S*([^ #]+)" '.github/workflows/*.yml' '.github/actions/**')

# Dockerfile: the syntax directive and every FROM that is not a build stage.
grep -qE "^# syntax=.+$DIGEST$" Dockerfile || fail Dockerfile "syntax directive"
stages=" $(grep -iE "^FROM$S.+$S[Aa][Ss]$S" Dockerfile | awk '{print $NF}' | tr '\n' ' ')"
while IFS=$'\t' read -r at ref; do
  [[ $stages == *" $ref "* || $ref =~ $DIGEST$ ]] || fail "$at" "$ref"
done < <(refs "^FROM$S" "FROM$S+([^ ]+)" Dockerfile)

# image: lines in compose and Kubernetes/Helm YAML. Template expressions are
# filled in at deploy time from pinned values.
while IFS=$'\t' read -r at ref; do
  [[ -z $ref || $ref == *'{{'* || $ref =~ $DIGEST$ ]] || fail "$at" "$ref"
done < <(refs "^$S*-?$S*image:$S*[^{ ]" "$S*-?$S*image:$S*\"?([^\" #]+)" docker-compose.yaml 'deploy/*.yaml')

# Helm values that split an image into repository and tag: the tag carries the digest.
while IFS=$'\t' read -r at ref; do
  [[ $ref =~ $DIGEST$ ]] || fail "$at" "image tag $ref"
done < <(refs "^$S*tag:$S*[^ ]" "$S*tag:$S*\"?([^\" #]+)" 'deploy/argocd/*.yaml')

# Helm charts the Makefile installs: an OCI reference with a digest, no chart repo index.
while IFS=$'\t' read -r at ref; do
  [[ $ref =~ ^oci://.+$DIGEST$ ]] || fail "$at" "chart $ref"
done < <(refs "^[A-Z_]+_CHART$S*:?=" "[A-Z_]+_CHART$S*:?=$S*([^ ]+)" Makefile)
git grep -nE "helm .*--repo" -- Makefile | while read -r l; do fail "${l%%:*}" "helm --repo"; done | grep . && bad=1

# Terraform modules: a git source at a commit (registry versions are tags).
# Providers are pinned by the hashes in .terraform.lock.hcl.
while IFS=$'\t' read -r at ref; do
  [[ $ref =~ ^\.\.?/ || $ref =~ ^git::.+\?ref=$SHA$ ]] || fail "$at" "module $ref"
done < <(refs "^$S*source$S*=$S*\"[^\"]+\"" "$S*source$S*=$S*\"([^\"]+)\"" 'infra/*.tf' | grep -v $'\thashicorp/')

# pnpm: one version with its hash in package.json, which corepack (Dockerfile)
# and pnpm/action-setup (CI) both read and verify.
grep -qE "\"packageManager\":$S*\"pnpm@[0-9.]+\+sha512\.[0-9a-f]{128}\"" package.json \
  || fail package.json "packageManager needs pnpm@<version>+sha512.<hash>"
git grep -nE "pnpm@[0-9]" -- Dockerfile | while read -r l; do fail "${l%%:*}" "pnpm version outside package.json"; done | grep . && bad=1
# pnpm/action-setup drops packageManager's hash; CI installs pnpm with corepack.
git grep -nE "uses:$S*pnpm/action-setup" -- .github/workflows | while read -r l; do fail "${l%:*}" "pnpm/action-setup (use corepack)"; done | grep . && bad=1

# Setup actions that download a tool or image by a moving name unless told otherwise.
# Prints file:line of each step using ACTION whose with: block lacks INPUT.
missing_input() { # ACTION INPUT_REGEX
  awk -v act="$1" -v re="$2" '
    function done_step() { if (s && !ok) print at; s=0 }
    FNR == 1 { done_step() }
    $0 ~ "uses:[[:space:]]*"act"@" { done_step(); s=1; ok=0; at=FILENAME":"FNR; next }
    s && /^[[:space:]]*- / { done_step() }
    s && $0 ~ re { ok=1 }
    END { done_step() }' .github/workflows/*.yml
}
missing_input google-github-actions/setup-gcloud "version:$S*[0-9]+\\.[0-9]+\\.[0-9]+" \
  | while read -r at; do fail "$at" "setup-gcloud without an exact version"; done | grep . && bad=1
missing_input docker/setup-buildx-action "driver-opts:.*image=.+@sha256:[0-9a-f]{64}" \
  | while read -r at; do fail "$at" "setup-buildx without a BuildKit image digest"; done | grep . && bad=1

[ "$bad" -eq 0 ] || { echo "Pin these by commit SHA or digest (README: Pinned dependencies)."; exit 1; }
echo "OK: actions, images, charts, modules and pnpm are pinned"
