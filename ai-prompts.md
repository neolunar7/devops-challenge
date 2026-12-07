# AI Prompts

Tools: Claude Code (Opus 5.5) with the pstack plugin — `/pstack:poteto-mode` for implementation,
`/pstack:interrogate` for adversarial review. Implementation prompts were first drafted with
`/pstack:poteto-help`. Only architecture, design-decision, and complex-debugging prompts are listed;
routine Q&A, approvals, progress checks, and small edits are omitted.

## 1. Containerization (Task 1)

- `/pstack:poteto-mode` Task 1 of the README: containerize this Next.js app with a production-grade Dockerfile. Done means: `docker compose up --build` from a clean checkout starts Postgres and the app, the DB migration runs without manual steps, and `curl localhost:3000` returns HTML containing the seeded currencies (Bitcoin etc.). The image runs as non-root and stays small. Show me the real curl output, `docker images` size, and `docker run --rm <image> id`. Don't touch Kubernetes yet. Commit when verified.

## 2. GKE on Terraform (Task 2)

- `/pstack:poteto-mode` Task 2 of the README: deploy the app to GKE in project moonpay-challenge-pc, as close to production-ready as possible. Provision everything with Terraform (cluster, Artifact Registry, networking, IAM, database); no click-ops. Reuse the images and the migrate-once design from Task 1. This is billed to my own card, so size for the smallest spend that is still genuinely HA: - HA means the app keeps serving through the loss of one pod or one zone. Prove it, don't assume it. - Smallest viable resource requests, sized from what the app actually uses (measure it), not round numbers. - Price the database both ways, zonal with automated backups vs regional HA, and let me pick. - Terraform a billing budget alert on the project. Before writing any code, show me the design and a monthly cost breakdown per resource (cluster mode, region, replicas and requests, database tier, load balancer, egress), what you'd change for real production, and what you're leaving out. Then let me review it. Stop and ask before every `terraform apply` / `destroy`. Done means, all shown with real command output: - `terraform apply` from scratch plus one documented deploy command brings it all up, and one command tears it all down - curl against the public endpoint returns HTML containing the seeded currencies - the migration runs once as its own step, and the app doesn't serve before it finishes - app replicas are spread across zones, and deleting an app pod during a curl loop causes no failed requests - app pods run non-root with a read-only root filesystem, and use Workload Identity (no service-account keys) - no plaintext secret in git or in Terraform state outputs - a pod that isn't the app can't reach the database - the HPA reads real metrics - the README gets a short cost section: estimated monthly total, and the teardown command. No CI/CD yet, that's step 3. Commit each verified piece separately.
- The proposed node pools ask for 200 GB of disk and nodes far larger than this app needs. Find a way to finish Task 2 without a quota increase, on roughly the equivalent of two AWS t4g.medium nodes, while keeping the HA requirements (survive one pod or one zone loss). Compare the options (Autopilot vs Standard, machine type, disk size) with monthly cost and let me pick.
- `/pstack:poteto-mode` Replace the hand-written GKE resources in infra/main/gke.tf with the official terraform-google-modules/kubernetes-engine module (private-cluster or beta-private-cluster, pinned version). No state migration: tear down with make destroy and rebuild from scratch. Keep behavior identical (zonal c, pool c+f, e2-custom-2-4096 pd-standard 30GB, autoscaling 1-2/zone, Dataplane V2, WI, private nodes+endpoint, DNS endpoint, Gateway API, Secret Manager add-on, least-privilege node SA, shielded nodes, SYSTEM_COMPONENTS only). Check each against module inputs and report gaps before writing code. Random suffix on Cloud SQL name. Stop and ask before make destroy and each apply. Done when make up builds from empty state, make verify passes, prove.sh pod-kill zone-loss passes with real output. Commit module switch on its own.

## 3. CI/CD

- `/pstack:poteto-mode` Step 3: CI/CD with GitHub Actions, no long-lived keys (WIF pool+provider limited to repo, CI SA least privilege; PR: lint/typecheck/docker build, tf fmt/validate/plan as PR comment, helm lint+template, image scan fail on HIGH/CRITICAL; main: build+push SHA images, helm upgrade via DNS endpoint, smoke check, rollback on failure; tf apply manual, ask before apply. Done: real PR green with plan comment, merge deploys new SHA (pod image + curl), broken PR fails, no SA key anywhere).
- `/pstack:poteto-mode` Move CD to Argo CD without Image Updater; compare deploy branch vs bot PR; digest in Git; values file from TF outputs; PreSync migration; post-deploy check + revert; Argo private, fits node pool; delete helm upgrade path; English. Add Cloud Router + NAT and an app egress NetworkPolicy with proof; NAT cost in README. Done when: merge deploys through Argo, live digest = scanned, broken release reverted, prove.sh passes, make up works, README updated, blockers listed first.
- `/pstack:poteto-mode`

  ```text
  Two changes to the Argo CD setup from PR #16. Keep: Actions builds and scans, the release pins the scanned app/migrate tag@sha256, Argo CD is the only deployer, failed releases are reverted, and main's ruleset (PR + 5 checks, no direct pushes) stays as it is for people.

  1. Drop the deploy/production branch; Argo CD follows main only.
     After the scan, deploy.yml opens a PR into main that changes only a release file (e.g. deploy/helm/currencies/values-release.yaml: both digests and appVersion), using a GitHub App token, and auto-merges it once the 5 checks pass. The currencies Application follows main and reads that file. Merging the bot PR must not start another build (filter on paths or on the actor). Revert on failure = another bot PR that restores the previous file.
     Creating and installing the GitHub App needs my browser. If no App exists yet, stop that part, list the exact steps for me (contents + pull requests read/write on this repo only; secret names as used in deploy.yml), and meanwhile build the fallback so main still deploys: Argo follows main with auto-sync off, and deploy.yml triggers a sync of the merge commit with the scanned digests as parameters. Say plainly that in the fallback the digest is not in Git.
     Once main deploys, remove what the branch needed: the deploy/production branch, its two rulesets, the deploy key, the DEPLOY_KEY environment secret, the root `releases` Application and project.

  2. Replace the Helm hooks with Argo CD hooks and sync waves. No helm.sh/hook annotations may remain in the chart. ServiceAccount and SecretProviderClass become normal managed resources in an early wave, the migrate Job is an Argo Sync hook that must finish before the Deployment rolls, and the Deployment and the rest come after it. Keep Helm only as the template renderer, and keep the Helm install of Argo CD itself.

  Done when:
  - a merge to main deploys through Argo, and the live Deployment image equals the digest the scan printed
  - the bot PR (or the fallback sync) is visible in the deploy log, and no second deploy runs for it
  - `rg 'helm.sh/hook' deploy/helm` prints nothing, and Argo's operationState for a release shows the migrate Job completing before the Deployment update
  - a release whose migration fails stops before the rollout; the old pods keep serving (probe during it) and the release is reverted
  - a broken-readiness release is reverted and the site keeps serving (probe during it)
  - scripts/prove.sh pod-kill zone-loss passes
  - the README's CI/CD section describes the release flow, the wave order, and why each of the three main-only options was or wasn't used
  - anything blocked on me is listed first, with exact steps
  ```

## 4. Security review & hardening

- `/pstack:interrogate` Adversarial review of everything this fork adds on top of upstream (Dockerfile, compose, infra, Helm chart, Makefile, prove.sh, workflows) as security engineer + SRE; break README's security/HA/CI-CD claims; prove each against live cluster or local run; read-only; rank by impact with fix + cost.
- `/pstack:poteto-mode` Keep repo public; fix the 9 verified interrogate findings with public visibility as a constraint (GitHub settings: main ruleset w/ PR + 5 ci jobs, production env main-only, outside-contributor approval, read-only GITHUB_TOKEN, Actions can't approve PRs, secret scanning+push protection, Dependabot; plan summary only in log+comment, edit PR #3 comment; no pull_request_target, skip terraform for fork PRs; gha-creds out of Docker context; smoke requires consecutive new-SHA responses; prove.sh DB check 3307 + positive control, policy/README consistent; ScheduleAnyway, dbPoolMax fits 20, NodeLocal DNSCache, budget excludes credits). Ask before apply. Done: red/fork PR can't merge, no billing ID in public log/comment, prove.sh passes, merge deploys + smoke reports new SHA.
- `/pstack:poteto-mode` Make the deployed image the one that was scanned. (ci.yml scans an unpushed PR build; deploy.yml rebuilds without scanning and deploys by tag. Record the digest make build pushes, scan it in deploy.yml before make deploy, deploy app and migrate as tag@sha256, pin cloud-sql-proxy by digest if cheap. Done when: before/after evidence, deploy log shows Trivy on app/migrate digests, live image and pod imageID carry the digest, scan exits 1 on a vulnerable image, local make build deploy works, README CI/CD section updated.)
- `/pstack:poteto-mode` Pin the Dockerfile's base images by digest (both FROM node:22.23-alpine and the syntax line), add dependabot.yml for docker + github-actions weekly, decide whether apk upgrade stays with a Trivy run of both variants. Done when: before/after shown, buildx --check and CI image jobs pass, Trivy exits 0, dependabot validates and is enabled, merge deploys with smoke OK, README updated.
- `/pstack:poteto-mode` Make every third-party artifact this repo pulls immutable: pinned by commit SHA or content digest, or checksum-verified, with each exception written down and justified. (inventory; pin; Dependabot keeps bumping; CI check for unpinned refs; Done when: inventory table in PR, CI check fails on throwaway unpinned action, Argo CD reinstalled pinned and Healthy plus a real release, README security section)

## 5. Reliability debugging

- `/pstack:poteto-mode` Hunt for settings that don't match a limit set somewhere else in this deployment, then fix the ones a run proves. (keepAliveTimeout vs LB 600 s, max-old-space-size, DB pool vs maxSurge, CPU limit throttling; boundaries LB↔Node, kubelet↔app, container↔runtime, app↔Cloud SQL, HPA↔scheduler↔node pool, Helm hooks↔rollout; prove each, fix proven ones in own commits, stop before terraform apply; done when findings table in PR, before/after runs, prove.sh pod-kill zone-loss passes, 20 RPS 5 min load test 0 5xx with throttling and memory headroom)
- `/pstack:poteto-mode` During a Cloud SQL HA failover, users get Next.js's default 500 error page for 2-8 seconds. Make a DB failover invisible or graceful (retry with backoff / last good result with "prices may be delayed" / branded 503 error page); classify transient errors from the last prove.sh logs; keep /api/health DB-independent. Done when: prove.sh zone-loss 0 non-200 during failover or all non-200 are branded 503 + Retry-After; 45 s table lock shows fallback; 20 RPS 5-min load test 0 5xx; README failover paragraph updated.
- `/pstack:poteto-mode` Check that pod shutdown is graceful end to end (like Spring Boot server.shutdown=graceful, timeout-per-shutdown-phase, readiness REFUSING_TRAFFIC). Trace one pod deletion with timestamps (preStop 40 s → SIGTERM → server.close() → last in-flight request → exit → proxy sidecar stops); slow request over SIGTERM, idle keep-alive (620 s) vs SIGKILL, proxy outlives last query, pg pool close, /api/health during preStop. Fix only what a run proves. Done when: deletion under 20 RPS and a slow request → 0 non-200, 0 cut; exit 143 before grace period; prove.sh pod-kill passes; README paragraph describes measured sequence.

## 6. Observability & image size

- `/pstack:poteto-mode`

  ```text
  Set up minimal observability with Cloud Monitoring, managed in Terraform (infra/main/monitoring.tf). Keep it cheap: no Managed Prometheus, no new agents.

  - Uptime check on https://<hostname>/api/health from at least 3 regions, and an alert when it fails from 2+ regions for 5 minutes.
  - Alerts: load balancer 5xx ratio > 5% for 5 min; app container restarts (more than 3 in 15 min); Cloud SQL CPU > 80%, disk > 80%, and connections near the 20 usable (> 16) for 10 min.
  - One dashboard: request rate, 5xx ratio and p95 latency from the LB, pod CPU/memory against limits, HPA replicas, and Cloud SQL CPU/connections.
  - Notifications go to an email channel that I create by hand in the console (display name "currencies-oncall"); Terraform finds it with a data source, so no email address is committed to this public repo. If it doesn't exist yet, list the exact console steps for me first and build the rest so that it plans cleanly once it does.
  - Each alert's documentation field says what to check first (one or two lines).

  Done when:
  - the alerts, the uptime check and the dashboard exist, and the CI plan comment shows only monitoring resources
  - a test proves an alert really fires and resolves: a temporary second uptime check against a path that returns 404 opens an incident and sends the email, then is removed and the incident closes. Production stays untouched.
  - the README has a short Observability section (what is watched, the thresholds and why, where to look first) and its cost line is updated with the measured or documented price
  - anything blocked on me is listed first, with exact steps
  ```
- `/pstack:poteto-mode`

  ```text
  Shrink the migrator image. It runs only `prisma migrate deploy`, but the migrator-deps stage installs the app's whole production dependency set, so next (214 MB), @prisma/client (72 MB), react and pg end up in it: node_modules is 545 MB and the image 950 MB.

  - Install only what the migrator runs: the prisma CLI, dotenv (prisma.config.ts) and anything lib/db-url.ts imports, at the versions in the existing pnpm-lock.yaml. Keep one lockfile; Dependabot must still bump prisma for both images.
  - The runner image and the app build stay the same.

  Done when:
  - `docker run --entrypoint sh <migrator> -c 'ls node_modules'` shows no next, react or @prisma/client, and the README or PR gives the before and after image size, measured
  - the migrator still applies migrations: locally against compose Postgres from an empty database, and in a real release on GKE (the migrate Job succeeds in the deploy run)
  - CI scans pass for both images
  ```
