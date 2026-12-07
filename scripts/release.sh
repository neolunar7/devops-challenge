#!/usr/bin/env bash
# Releases through Argo CD and a pull request into main. A release is one file
# on main, deploy/argocd/release/currencies.yaml: the currencies Application
# pinned to a main commit for the chart and to the app and migrate images that
# commit built, by digest. Argo CD's root Application `releases` follows that
# directory on main and applies it.
#
#   scripts/release.sh pr [COMMIT]    open the release PR for COMMIT (default HEAD),
#                                     auto-merge it after the required checks, wait
#   scripts/release.sh wait [COMMIT]  wait until Argo CD runs that release, Healthy
#   scripts/release.sh revert         PR main back to the release before the current one
#
# GitHub calls use GH_TOKEN (deploy.yml passes a GitHub App token), else gh's
# login. Image refs come from .build/<name>.ref (written by `make build`) when
# they match the commit, otherwise from Artifact Registry by tag, and are
# always tag@sha256.
set -euo pipefail

FILE=deploy/argocd/release/currencies.yaml
TIMEOUT_S=${RELEASE_TIMEOUT_S:-600}
MERGE_TIMEOUT_S=${RELEASE_MERGE_TIMEOUT_S:-1200}

origin=$(git remote get-url origin)
repo=$(sed -E 's#^(git@github.com:|https://github.com/)##; s#\.git$##' <<<"$origin")
# https://github.com/OWNER/REPO.git, the URL Argo CD reads the public repo from.
repo_url="https://github.com/$repo.git"

commit() { git rev-parse --verify "${1:-HEAD}^{commit}"; }

image_ref() { # NAME SHORT_SHA
  local f=".build/$1.ref" ar digest
  if [ -f "$f" ] && grep -q ":$2@sha256:" "$f"; then cat "$f"; return; fi
  ar=$(terraform -chdir=infra/main output -raw artifact_repo)
  digest=$(gcloud artifacts docker images describe "$ar/$1:$2" --format='value(image_summary.digest)')
  [ -n "$digest" ] || { echo "release: no image $ar/$1:$2" >&2; return 1; }
  echo "$ar/$1:$2@$digest"
}

# Opens a PR into main that sets FILE to CONTENT_PATH, auto-merges it once the
# required checks pass, and waits until it is merged.
open_pr() { # BRANCH TITLE BODY CONTENT_PATH
  local branch=$1 title=$2 body=$3 content=$4 main blob head pr state deadline
  if gh api "repos/$repo/contents/$FILE?ref=main" -q .content 2>/dev/null | base64 -d | cmp -s - "$content"; then
    echo "release: main already has this release"; return
  fi
  main=$(gh api "repos/$repo/git/ref/heads/main" -q .object.sha)
  gh api -X DELETE "repos/$repo/git/refs/heads/$branch" >/dev/null 2>&1 || true
  gh api "repos/$repo/git/refs" -f ref="refs/heads/$branch" -f sha="$main" >/dev/null
  blob=$(gh api "repos/$repo/contents/$FILE?ref=$branch" -q .sha 2>/dev/null || true)
  head=$(gh api -X PUT "repos/$repo/contents/$FILE" -f branch="$branch" -f message="$title" \
    -f content="$(base64 <"$content" | tr -d '\n')" ${blob:+-f sha="$blob"} -q .commit.sha)
  pr=$(gh pr create -R "$repo" --base main --head "$branch" --title "$title" --body "$body")
  echo "opened $pr"
  # Merges only the commit written here, not anything pushed to the branch later.
  gh pr merge -R "$repo" "$pr" --auto --merge --match-head-commit "$head" >/dev/null
  deadline=$((SECONDS + MERGE_TIMEOUT_S))
  while [ "$SECONDS" -lt "$deadline" ]; do
    state=$(gh pr view -R "$repo" "$pr" --json state -q .state)
    case $state in
      MERGED) gh api -X DELETE "repos/$repo/git/refs/heads/$branch" >/dev/null 2>&1 || true
              echo "merged $pr"; return ;;
      CLOSED) echo "release: $pr was closed without merging" >&2; return 1 ;;
    esac
    sleep 15
  done
  echo "FAILED: $pr not merged after ${MERGE_TIMEOUT_S}s" >&2
  return 1
}

pr() {
  local sha short app migrate tmp
  sha=$(commit "${1:-}"); short=$(git rev-parse --short "$sha")
  # Argo CD reads the chart at this commit from GitHub.
  git fetch -q origin
  [ -n "$(git branch -r --contains "$sha")" ] || { echo "release: push $short to GitHub first" >&2; return 1; }
  app=$(image_ref app "$short"); migrate=$(image_ref migrate "$short")
  tmp=$(mktemp); trap 'rm -f "$tmp"' RETURN
  git show "$sha:deploy/argocd/currencies.yaml" | sed \
    -e "s#REPO_URL#$repo_url#" -e "s#REVISION#$sha#" -e "s#APP_IMAGE#$app#" \
    -e "s#MIGRATE_IMAGE#$migrate#" -e "s#APP_VERSION#$short#" >"$tmp"
  open_pr "release/$short" "release: $short" \
    "Releases $short, built and scanned by deploy.yml.

- app: \`$app\`
- migrate: \`$migrate\`" "$tmp"
}

revert() {
  local cur prev to tmp
  git fetch -q origin main
  # The two newest versions of the release file on main: the failed one, then the one before.
  { read -r cur; read -r prev; } < <(git log -n2 --format=%H origin/main -- "$FILE")
  [ -n "${prev:-}" ] || { echo "release: no earlier release to revert to" >&2; return 1; }
  tmp=$(mktemp); trap 'rm -f "$tmp"' RETURN
  git show "$prev:$FILE" >"$tmp"
  to=$(awk '/targetRevision:/ {print $2; exit}' "$tmp")
  open_pr "revert/$(git rev-parse --short "$cur")" "revert: release $(git rev-parse --short "$to") again" \
    "deploy.yml could not make the newest release healthy, so this restores the release before it." "$tmp"
  echo "reverted to: $to"
}

wait_release() {
  local sha deadline s want since retried=
  sha=$(commit "${1:-}")
  # When the release file last changed on main. A sync that started before
  # then belongs to an earlier attempt, such as a failed release of the same
  # commit that was reverted, and must not decide this one. Argo CD's
  # automated sync does not retry a revision whose last attempt failed, so
  # that case gets one sync requested here (RETRY).
  git fetch -q origin main
  since=$(TZ=UTC git log -1 --date=format-local:%Y-%m-%dT%H:%M:%SZ --format=%cd origin/main -- "$FILE")
  deadline=$((SECONDS + TIMEOUT_S))
  while [ "$SECONDS" -lt "$deadline" ]; do
    # Ask Argo CD to read main now instead of at its next poll.
    kubectl -n argocd annotate application releases argocd.argoproj.io/refresh=normal --overwrite >/dev/null
    s=$(kubectl -n argocd get application currencies -o json 2>/dev/null | jq -r --arg sha "$sha" --arg since "$since" '
      [ .spec.source.targetRevision, .status.sync.revision, .status.sync.status, .status.health.status,
        (.status.operationState.operation.sync.revision // ""), (.status.operationState.phase // "none"),
        (.status.operationState.startedAt // "") ]
      as [$want, $rev, $sync, $health, $oprev, $op, $opstart]
      | (if $oprev == $sha and ($op == "Failed" or $op == "Error") and $opstart >= $since then "FAILED"
         elif $want == $sha and $oprev == $sha and ($op == "Failed" or $op == "Error") then "RETRY"
         # A revert to a release that is still live needs no new sync, so the
         # last operation can belong to another commit; it only must be over.
         elif $want == $sha and $rev == $sha and $sync == "Synced" and $health == "Healthy"
           and ($op == "Succeeded" or ($oprev != $sha and $op != "Running" and $op != "Terminating")) then "OK"
         else "WAIT" end)
        + " target=\($want[0:7]) synced=\($rev[0:7]) sync=\($sync) health=\($health) op=\($op)"' || echo "WAIT no application yet")
    echo "$s"
    case $s in
      RETRY*)
        if [ -z "$retried" ]; then
          retried=1
          kubectl -n argocd patch application currencies --type merge -p \
            "{\"operation\":{\"initiatedBy\":{\"username\":\"release.sh\"},\"sync\":{\"revision\":\"$sha\",\"prune\":true,\"syncOptions\":[\"CreateNamespace=true\"]}}}" >/dev/null
        fi ;;
      FAILED*) echo "FAILED: Argo CD could not sync $(git rev-parse --short "$sha")" >&2; return 1 ;;
      OK*)
        want=$(kubectl -n argocd get application currencies -o jsonpath='{.spec.source.helm.parameters[?(@.name=="image.app")].value}')
        [ "$(kubectl -n currencies get deploy currencies -o jsonpath='{.spec.template.spec.containers[?(@.name=="app")].image}')" = "$want" ] \
          || { echo "release: Deployment image is not $want" >&2; return 1; }
        echo "OK: Argo CD runs $(git rev-parse --short "$sha") with $want"
        return ;;
    esac
    sleep 10
  done
  echo "FAILED: release $(git rev-parse --short "$sha") not Synced and Healthy after ${TIMEOUT_S}s" >&2
  return 1
}

case "${1:-}" in
  pr) pr "${2:-}" ;;
  wait) wait_release "${2:-}" ;;
  revert) revert ;;
  *) sed -n '2,16p' "$0" >&2; exit 2 ;;
esac
