#!/usr/bin/env bash
# Releases through Argo CD. A release is one commit on the deploy/production
# branch: production/currencies.yaml, the currencies Application pinned to a
# main commit and to the app and migrate images that commit built, by digest.
#
#   scripts/release.sh push [COMMIT]   write and push the release for COMMIT (default HEAD)
#   scripts/release.sh wait [COMMIT]   wait until Argo CD runs that release, Synced and Healthy
#   scripts/release.sh revert          push a commit that restores the previous release
#
# Image refs come from .build/<name>.ref (written by `make build`) when they
# match the commit, otherwise from Artifact Registry by tag, and are always
# tag@sha256. RELEASE_REMOTE overrides where the branch is pushed (deploy.yml
# uses the deploy key); it defaults to this checkout's origin.
set -euo pipefail

BRANCH=deploy/production
FILE=production/currencies.yaml
TIMEOUT_S=${RELEASE_TIMEOUT_S:-600}

origin=$(git remote get-url origin)
# https://github.com/OWNER/REPO.git, the URL Argo CD reads the public repo from.
repo_url=$(sed -E 's#^git@github.com:#https://github.com/#; s#(\.git)?$#.git#' <<<"$origin")
remote=${RELEASE_REMOTE:-$origin}

commit() { git rev-parse --verify "${1:-HEAD}^{commit}"; }

image_ref() { # NAME SHORT_SHA
  local f=".build/$1.ref" repo digest
  if [ -f "$f" ] && grep -q ":$2@sha256:" "$f"; then cat "$f"; return; fi
  repo=$(terraform -chdir=infra/main output -raw artifact_repo)
  digest=$(gcloud artifacts docker images describe "$repo/$1:$2" --format='value(image_summary.digest)')
  [ -n "$digest" ] || { echo "release: no image $repo/$1:$2" >&2; return 1; }
  echo "$repo/$1:$2@$digest"
}

checkout_branch() { # DIR
  if git ls-remote --exit-code --heads "$remote" "$BRANCH" >/dev/null; then
    git clone -q --depth 2 --branch "$BRANCH" "$remote" "$1"
  else
    git init -q -b "$BRANCH" "$1" && git -C "$1" remote add origin "$remote"
  fi
  git -C "$1" config user.name "${GIT_AUTHOR_NAME:-release}"
  git -C "$1" config user.email "${GIT_AUTHOR_EMAIL:-release@users.noreply.github.com}"
}

push() {
  local sha short app migrate dir
  sha=$(commit "${1:-}"); short=$(git rev-parse --short "$sha")
  # Argo CD reads the chart at this commit from GitHub.
  git fetch -q origin
  [ -n "$(git branch -r --contains "$sha")" ] || { echo "release: push $short to GitHub first" >&2; return 1; }
  app=$(image_ref app "$short"); migrate=$(image_ref migrate "$short")
  dir=$(mktemp -d); trap 'rm -rf "$dir"' RETURN
  checkout_branch "$dir"
  mkdir -p "$dir/$(dirname "$FILE")"
  git show "$sha:deploy/argocd/currencies.yaml" | sed \
    -e "s#REPO_URL#$repo_url#" -e "s#REVISION#$sha#" -e "s#APP_IMAGE#$app#" \
    -e "s#MIGRATE_IMAGE#$migrate#" -e "s#APP_VERSION#$short#" >"$dir/$FILE"
  git -C "$dir" add "$FILE"
  if git -C "$dir" diff --cached --quiet; then echo "release: $short is already the release"; return; fi
  git -C "$dir" commit -q -m "release: $short" -m "app: $app" -m "migrate: $migrate"
  git -C "$dir" push -q origin "HEAD:$BRANCH"
  echo "released $short: $app $migrate"
}

revert() {
  local dir; dir=$(mktemp -d); trap 'rm -rf "$dir"' RETURN
  checkout_branch "$dir"
  git -C "$dir" revert --no-edit HEAD >/dev/null
  git -C "$dir" push -q origin "HEAD:$BRANCH"
  echo "reverted to: $(grep -m1 'targetRevision:' "$dir/$FILE" | awk '{print $2}')"
}

wait_release() {
  local sha want deadline s
  sha=$(commit "${1:-}")
  # Ask Argo CD to read the branch now instead of at its next poll.
  kubectl -n argocd annotate application releases argocd.argoproj.io/refresh=normal --overwrite >/dev/null
  deadline=$((SECONDS + TIMEOUT_S))
  while [ "$SECONDS" -lt "$deadline" ]; do
    s=$(kubectl -n argocd get application currencies -o json 2>/dev/null | jq -r --arg sha "$sha" '
      [ .spec.source.targetRevision, .status.sync.revision, .status.sync.status,
        .status.health.status, (.status.operationState.phase // "none") ] as [$want, $rev, $sync, $health, $op]
      | "\(if $want == $sha and $rev == $sha and $sync == "Synced" and $health == "Healthy" and $op == "Succeeded" then "OK" else "WAIT" end) target=\($want[0:7]) synced=\($rev[0:7]) sync=\($sync) health=\($health) op=\($op)"' || echo "WAIT no application yet")
    echo "$s"
    if [[ $s == OK* ]]; then
      want=$(kubectl -n argocd get application currencies -o jsonpath='{.spec.source.helm.parameters[?(@.name=="image.app")].value}')
      [ "$(kubectl -n currencies get deploy currencies -o jsonpath='{.spec.template.spec.containers[?(@.name=="app")].image}')" = "$want" ] \
        || { echo "release: Deployment image is not $want" >&2; return 1; }
      echo "OK: Argo CD runs $(git rev-parse --short "$sha") with $want"
      return
    fi
    sleep 10
  done
  echo "FAILED: release $(git rev-parse --short "$sha") not Synced and Healthy after ${TIMEOUT_S}s" >&2
  return 1
}

case "${1:-}" in
  push) push "${2:-}" ;;
  wait) wait_release "${2:-}" ;;
  revert) revert ;;
  *) sed -n '2,15p' "$0" >&2; exit 2 ;;
esac
