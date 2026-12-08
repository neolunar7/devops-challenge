# :rocket: DevOps Challenge

:wave: Hello and welcome to the DevOps Challenge! https://github.com/moonpay/devops-challenge

We're excited to see what you can do! This take-home exercise is your time to **show off your technical skills and aptitude**. We want to understand how you think, how you solve problems, and how you apply DevOps principles to real-world scenarios.

This exercise uses a simple Next.js application, but our focus is on your DevOps expertise—working with Containers, CI/CD, and Infrastructure as Code (IaC).

> **Note:** For development setup, scripts, and project structure details, see [DEVELOPMENT.md](DEVELOPMENT.md).

## :dart: Goal

Deploy the provided Next.js application in a **production-ready** manner.

## :clipboard: Requirements

You should be comfortable with:
1.  **Docker**: Building and running containers.
2.  **CI/CD & IaC**: Tools like GitHub Actions, Terraform, etc.
3.  **Orchestration**: Kubernetes (GKE or local).
4.  **Git**: Version control.

## :wrench: Tasks

### Task 1: Containerize the Application :package:

1.  Write a `Dockerfile` to containerize the application. :whale:
    *   Ensure it follows best practices for a Next.js application.
2.  Build and run the container locally to verify it works. :hammer_and_wrench:

### Task 2: Deploy the Application :rocket:

1.  Deploy the application to **Kubernetes** (GKE or a local cluster such as kind, minikube, or Docker Desktop).
2.  Ensure the solution is **as close to production-ready as possible**. Consider aspects like:
    *   Security
    *   Scalability
    *   Reliability
3.  Demonstrate that the application is reachable and returns the _Latest Crypto Prices_. :globe_with_meridians:

## :hourglass_flowing_sand: Time & Expectations

This is a take-home exercise — complete it on your own time and submit when you're ready. We want to see your best work! Be prepared to walk us through your solution and decision-making during the interview.

## :robot: AI Usage

If you use AI tools to assist with this challenge, please bring the prompts you used to the interview. The interviewers would like to understand how you arrived at your solution.

Good luck! :four_leaf_clover:

## Running locally

Docker Compose builds both Dockerfile targets and starts Postgres, runs the migrations once, then starts the app:

```bash
docker compose up --build
```

Open http://localhost:3000. `curl localhost:3000/api/health` returns `{"status":"ok","version":"unknown"}` (the version is set only on GKE). The `migrate` service runs `prisma migrate deploy` and exits, and the `nextjs` service starts only after it succeeds. `docker compose down -v` stops everything and deletes the database volume.

## Deploying to GKE

The app runs on a GKE Standard cluster in `us-central1` (zonal control plane in `us-central1-c`, two `e2-custom-2-4096` nodes in zones c and f) behind a global external Application Load Balancer. Terraform in `infra/` creates the cloud resources, with the cluster built by the official [`terraform-google-modules/kubernetes-engine`](https://registry.terraform.io/modules/terraform-google-modules/kubernetes-engine/google/latest/submodules/private-cluster) `private-cluster` module. Argo CD in the cluster deploys the Helm chart in `deploy/helm/currencies`. The `Makefile` runs all of it.

### Prerequisites

- Owner on the Google Cloud project `moonpay-challenge-pc`, with billing enabled. The project is fixed in the code, so `make up` works only there. To deploy into another project, change it in:
  - `project_id` in `infra/bootstrap/main.tf` and `infra/main/main.tf`
  - the state bucket in `infra/main/versions.tf` (`<project>-tfstate`; a Terraform backend cannot read variables)
  - `github_repository` in `infra/bootstrap/main.tf`, if the fork is not `neolunar7/devops-challenge`
  - the Workload Identity provider (it holds the project number) and the service account emails in `.github/workflows/ci.yml` and `deploy.yml`
- `gcloud`, logged in with `gcloud auth login` and `gcloud auth application-default login`.
- `gke-gcloud-auth-plugin` (`gcloud components install gke-gcloud-auth-plugin`).
- `terraform` 1.15, `docker` with `buildx`, `helm` (tested with 4.3), `kubectl`, and `jq`.
- A clone of this repository on GitHub with push access: Argo CD reads the chart and the release from GitHub.

Every target checks that these tools are installed before it runs.

### Commands

Run `make up` to create everything, then `make verify` to check the public URL.

| Target | What it does |
| --- | --- |
| `make infra` | Runs `terraform init` and `terraform apply` in `infra/bootstrap` (the state bucket), then in `infra/main`. Terraform asks for approval before each apply. |
| `make build` | Builds the `runner` and `migrator` Dockerfile targets for `linux/amd64` and pushes them as `app:<git short sha>` and `migrate:<git short sha>` to the Artifact Registry repo from the `artifact_repo` output. |
| `make values` | Writes `deploy/helm/currencies/values-production.yaml` from `terraform -chdir=infra/main output -json`. The values are resource names, not secrets, and the file is committed because Argo CD renders the chart from Git. |
| `make argocd` | Gets cluster credentials through the DNS-based control plane endpoint, installs or upgrades Argo CD (chart `argo/argo-cd` 10.20.3), and applies its projects and the root Application `releases`, which follows the release file on `main`. |
| `make deploy` | Runs `values` and `argocd`, then `scripts/release.sh pr` and `wait`: opens a PR that pins `HEAD` and its image digests in the release file, waits for it to merge after the required checks, and waits until Argo CD reports `HEAD` Synced and Healthy with the release's app digest running. Fails if `values-production.yaml` has uncommitted changes. |
| `make verify` | Fetches `https://<hostname>` until the page shows `Bitcoin`, for up to 30 minutes. The first deploy waits for the load balancer and the Google-managed certificate. |
| `make destroy` | Deletes the Argo CD Applications, then the `currencies` namespace, uninstalls Argo CD, and runs `terraform destroy` on `infra/main`. The state bucket from `infra/bootstrap` stays. |
| `make up` | Runs `infra`, `build`, and `deploy` in order. |

`make build` tags images with the current commit, so commit before you build. `make deploy` releases `HEAD`, which must be pushed to GitHub. On this repository releases go through CI (see [CI/CD](#cicd)).

### Architecture

```
            https://<static ip>.sslip.io
                       |
   Global external Application Load Balancer
   (Gateway API, Certificate Manager cert map, HTTP redirects to HTTPS)
                       |  container-native NEGs, health check on /api/health
                       v
   GKE Standard, 2 x e2-custom-2-4096 in c and f, private nodes, ns "currencies"
   +----------------------------------------------------------+
   | Deployment, 2 to 4 pods spread over zones                |
   |   app (Next.js, :3000)                                   |
   |   cloud-sql-proxy native sidecar (127.0.0.1:5432)        |
   |   /var/run/secrets/db/url  <- Secret Manager CSI add-on  |
   | Job "currencies-migrate" (Sync hook, prisma migrate)     |
   +----------------------------------------------------------+
   ns "argocd": Argo CD, syncs the release file on main      
                       |  private IP, TLS on port 3307
                       v
   Cloud SQL for PostgreSQL 17, REGIONAL (HA), private IP only
```

The app pods reach Google APIs through Private Google Access. Cloud NAT gives the cluster outbound internet access, which Argo CD needs to pull its images and read GitHub. The app and migration pods cannot use it: their egress NetworkPolicy allows only DNS, the GKE metadata server, Cloud SQL on 3307, and 443 to `private.googleapis.com` (`199.36.153.8/30`). The pods' `hostAliases` resolve `sqladmin.googleapis.com`, the one Google API the Cloud SQL proxy calls, to that range.

### Technology choices

Each row names the alternative that was weighed and why this one won. The sections after this one give the measured details.

| Area | Chosen | Alternatives | Why |
| --- | --- | --- | --- |
| Deploy | Argo CD (pull) | `helm upgrade` from CI (push) | No workflow writes to the cluster: CI only commits the release file, and Argo CD applies it. `ci-deploy` keeps `roles/container.developer` to read rollout status. Argo CD reverts manual changes (`selfHeal`) and deletes objects removed from the chart (`prune`). Sync waves run the migration Job before the Deployment changes (see [the wave table](#design-choices)). |
| Packaging | Helm chart | Kustomize | For one app in one environment both work. Helm is chosen for the expected next steps: more apps that share one chart with their own values, and per-environment options. Today the chart is specific to this app (Cloud SQL proxy, migration Job). Sharing it would move those behind values. Argo CD renders it with `helm template`, so no Helm release state lives in the cluster. |
| Cluster | GKE Standard, zonal control plane, nodes in 2 zones | Autopilot, regional control plane, local kind | Autopilot could not place nodes in a second zone under the free-trial SSD quota (see [Cost](#cost)). A regional control plane costs $73 a month, and the free tier covers one zonal cluster. Losing the control-plane zone stops changes, not the running app. |
| TLS and hostname | Certificate Manager cert on `<ip>.sslip.io` | own domain in Cloud DNS | The challenge has no domain. sslip.io resolves to the static IP, so a Google-managed certificate can be issued. A real setup would use its own domain. |
| Database | Cloud SQL for PostgreSQL, HA | Postgres StatefulSet in the cluster | Google runs failover, backups and minor upgrades. A StatefulSet would need a replication operator, backup jobs and disk handling across zones. |
| DB connection | Cloud SQL Auth Proxy sidecar, private IP, connector required | direct TCP with a password only | Only an identity with `roles/cloudsql.client` can connect, so a leaked password alone is not enough (see [the database section](#design-choices)). |
| Secrets | Secret Manager, mounted by the GKE CSI add-on | Kubernetes Secret | The password never becomes a Kubernetes Secret. The add-on is managed by GKE, so there is no extra controller to run or upgrade. |
| Cloud auth | Workload Identity (pods) and Workload Identity Federation (GitHub Actions) | service account JSON keys | No long-lived key exists to leak or rotate. |
| Image scan | Trivy, fail on fixed HIGH/CRITICAL | no scan, fail on all findings | Failing on unfixed findings would block every release on CVEs nobody can fix yet. The deploy job scans the exact digest that it releases. |
| Infra changes | Terraform, applied by hand with `make infra` | `terraform apply` in CI | Apply needs project-wide admin rights. CI has only `ci-plan` (read) and `ci-deploy` (images and GKE). The plan is reviewed in the PR comment. |
| Monitoring | Cloud Monitoring with built-in GKE, LB and Cloud SQL metrics | Managed Prometheus | No agent and no extra cost for an app of this size. See [Observability](#observability) for what it does not cover. |

### Design choices

**The migration is an Argo CD Sync hook.** The Job runs `prisma migrate deploy` once per release. Argo CD applies the chart in sync waves and waits for each wave to be healthy before the next:

| Wave | Objects | Why here |
| --- | --- | --- |
| -2 | ServiceAccount, SecretProviderClass, NetworkPolicies | the Job pod needs the account and the secret volume, and runs under the same network rules as the app |
| -1 | Job `currencies-migrate` (`argocd.argoproj.io/hook: Sync`) | a hook is recreated on every sync, so the migration runs once per release; Argo CD waits for the Job to complete |
| 0 | Deployment, Service, HPA, PDB, Gateway, routes and policies | the new pods start only after the migration succeeded |

A failed migration fails the sync before wave 0, and the old pods keep serving. An init container would run the migration in every pod, on every restart and scale-up, and several pods would race for the migration lock. Because old pods serve while the Job runs, each migration must stay compatible with the previous app version. The Job's delete policy is `BeforeHookCreation`, so the finished Job stays until the next sync and its result can be read. The chart has no Helm hooks: Argo CD renders it with `helm template`, and the ServiceAccount and SecretProviderClass are normal objects that Argo CD tracks, updates in place and prunes.

**The Cloud SQL Auth Proxy is a native sidecar.** It is an init container with `restartPolicy: Always`. Its startup probe must pass before the app or the migration starts. Kubernetes stops it only after the main container exits. The app keeps its database connection while it drains, and the Job completes when the migration exits. The proxy connects over private IP with IAM-authorized TLS, and Cloud SQL rejects direct connections (`connector_enforcement = REQUIRED`). The proxy has startup and liveness probes but no readiness probe, so a database outage does not take every pod out of the load balancer.

**The app container has only a readiness probe.** `/api/health` returns a static response, so a startup or liveness probe on it would check the same thing as readiness. With no liveness probe, a startup probe has nothing to hold back. A crash or a V8 heap OOM exits the process, and the kubelet restarts it without a liveness probe. A liveness probe would mostly add restarts when the event loop is slow under load, after readiness has already taken the pod out of the load balancer. The cost: a pod whose event loop stays blocked for good stays out of the load balancer but keeps its slot until someone deletes it.

**The database URL comes from Secret Manager.** The GKE Secret Manager add-on mounts the secret as `/var/run/secrets/db/url`. The app and the migrator read it through `POSTGRES_PRISMA_URL_FILE`. No Kubernetes Secret holds the password. Pods get Google credentials through Workload Identity, so no pod mounts a Kubernetes API token.

**Pod deletion drops no requests.** It works like Spring Boot's `server.shutdown=graceful`. A traced deletion under 20 requests a second, with one slow request held over the moment of `SIGTERM`, measured this sequence:

| After delete | What happens |
|---|---|
| 0 s | Kubernetes removes the pod from the Service endpoints, and the NEG controller detaches it from the load balancer. The `preStop` hook starts its 40-second sleep, and the app keeps serving. |
| 16 s | The load balancer sends the pod its last request. |
| 41 s | `SIGTERM`. Next.js calls `server.close()`. It refuses new connections and closes idle keep-alive connections at once, so the 620-second keepalive does not hold the pod open. Responses still in flight get `Connection: close`. |
| 45 s | The slow request, started 0.7 seconds before `SIGTERM`, finishes with 200 and fresh prices after 4.8 seconds. The app exits with code 143, its own `SIGTERM` exit, not a `SIGKILL`. |
| 45.2 s | The Cloud SQL Auth Proxy sidecar gets `SIGTERM` only after the app's last database connection has closed, and exits with code 0. |

The load got 1,916 of 1,916 requests with 200. `/api/health` stays 200 during the sleep, because the load balancer stops sending when the endpoint is removed, not when a health check fails. The app does not close its `pg` pool: no query is running at exit, and the proxy logs a normal client close. Next.js has no shutdown timeout of its own. The limit is `terminationGracePeriodSeconds: 75`, which leaves 35 seconds after the sleep, and every request already stops within the load balancer's 30-second backend timeout. `scripts/prove.sh pod-kill` deletes a pod during a 90-second request loop at 5 requests a second. The last run had 0 failures in 155 requests.

**Rollouts and zone loss keep capacity.** The Deployment runs at least 2 pods, spread across zones with `maxSkew: 1` and `whenUnsatisfiable: ScheduleAnyway`. The scheduler puts the pods in different zones while both zones have nodes. When a zone is lost, the surviving zone takes the replacement pod and any HPA scale-out. A hard `DoNotSchedule` rule kept the replacement Pending for the whole outage, so one pod carried all traffic. Pods do not move back on their own when the zone returns; the next rollout spreads them again. Rollouts use `maxUnavailable: 0`. GKE adds a NEG readiness gate, so a new pod counts as ready only after the load balancer health check passes. The PodDisruptionBudget keeps 1 pod during node upgrades. The HPA scales from 2 to 4 pods at 70% CPU of the app container. `db-f1-micro` allows 25 connections. Postgres reserves 3 for superusers and Cloud SQL's own agent holds about 2, which leaves 20 for the app. Each pod uses at most 3, so the peak of 5 pods (4 plus a rollout's surge pod) and the migration Job stays at about 17.

**Limits agree across layers.** Each setting below is sized against a limit that another layer sets:

- Node keeps idle connections open for 620 seconds (`KEEP_ALIVE_TIMEOUT`). The load balancer reuses backend connections for up to 600 seconds and that cannot be changed. With Node's default of 5 seconds, the load balancer sometimes sent a request on a connection the pod was closing, and returned 503 `backend_connection_closed_before_data_sent_to_client`.
- V8's heap is capped at 160 MiB (`--max-old-space-size`) inside the 256 MiB container. Without the cap, Node sets the heap limit from the container limit (259 MiB). The kernel then kills the pod (`OOMKilled`) before V8 collects garbage at its own limit.
- A query or a wait for a pool connection fails after 5 seconds, well inside the load balancer's 30-second backend timeout. Without it, a locked table held every request until the load balancer answered 504 at 30 seconds.
- The app requests 250m CPU with a 1000m limit. At 20 requests a second a pod uses about 250m, in bursts past 500m, so the old 500m limit throttled a fifth of the scheduling periods.
- Load balancer request logs are on, so every 5xx records why the load balancer returned it.

At 20 requests a second for 5 minutes through the load balancer, 5,979 of 5,979 requests succeeded. CPU throttling fell to 3 to 6% of periods, and memory peaked at 109 MiB of 256 MiB. The HPA scales to its maximum of 4 pods at this rate, at about 50 to 65% of the CPU request.

**DNS survives a zone loss.** The cluster runs NodeLocal DNSCache, a DNS cache on every node. Both `kube-dns` replicas can run in one zone, and the zonal control plane cannot move them if that zone is lost. With the node cache, names outside the cluster, such as `sqladmin.googleapis.com` that the Cloud SQL proxy needs, resolve through the node's metadata server without `kube-dns`.

**Measured with `scripts/prove.sh zone-loss`.** Draining both nodes in zone f during a request loop gave 0 failures in 218 requests. A Cloud SQL HA failover is not seamless for the database. Across seven measured failovers the operation took 26 seconds to 3 minutes 44 seconds, and queries failed for between 0 and about 90 seconds of it. Users no longer see an error page during it. With the latest build, prove.sh's failover check had 0 non-200 responses in 302 requests, and the app logged errors from 16:54:43 to 16:54:55.

**A database failover shows the last good prices.** The page is a list of prices, so slightly old data beats an error. `lib/currencies.ts` handles a failed query in three steps:

1. It retries for up to 2 seconds, with backoff from 100 ms, but only on errors that a failover causes: `Connection terminated unexpectedly`, and Postgres codes `57P01` to `57P03` while the new primary starts. The app logged only these during real failovers. Timeouts are not retried, because they already took 5 seconds.
2. If the query still fails, the page shows the last prices this pod fetched in the past 15 minutes, with "Prices may be delayed. Last updated HH:MM:SS UTC.". It refreshes itself after 10 seconds. For the next 3 seconds the pod serves those prices without asking the database, and after that one request at a time checks whether the database is back. Without this, every request waited out the 5-second timeout.
3. A pod with no earlier result shows "Prices are briefly unavailable" and refreshes after 5 seconds.

Every case returns HTTP 200. `/api/health` never touches the database, so a failover cannot fail readiness and take pods out of the load balancer. `DB_RETRY_BUDGET_MS` and `DB_STALE_MAX_AGE_MS` change the retry budget and the oldest result worth showing.

How the options compared, each against a real failover:

| Option | Result |
|---|---|
| Retry only, 2 seconds | 28 of 712 requests showed "unavailable". The errors lasted longer than the retry budget. |
| Last good result only | 0 errors, but every stale page waited for the 5-second timeout, and two took 27 seconds. `statement_timeout` runs on the server, so a query sent to a primary that stopped answering waited for TCP. A client-side `query_timeout` fixes it. |
| Both, with the 3-second pause and one probe | 0 errors in 302 requests (prove.sh), 0 in 699 (a short failover), and 1 load balancer `failed_to_connect_to_backend` 503 in 712 that came before the database errors. |

A 45-second table lock gave 40 of 40 pages with the last good prices, the slowest in 7.5 seconds.

**The network is deny by default in the app's namespace.** The cluster uses GKE Dataplane V2, which enforces NetworkPolicy. The chart denies all ingress and egress in the `currencies` namespace, then allows these flows for the app and migration pods only:

- Ingress to the app on port 3000 from the load balancer ranges `35.191.0.0/16` and `130.211.0.0/22`.
- DNS to `kube-dns` and `node-local-dns` in `kube-system`, and to `169.254.20.10`.
- The GKE metadata server for Workload Identity.
- Cloud SQL on port 3307 in the private services access range.
- Port 443 for Google APIs, which the proxy calls.

**The database accepts only the app's identity.** Inside `currencies`, NetworkPolicy blocks every pod but the app and the migration Job from the database port. Pods in other namespaces have no NetworkPolicy and can reach the port, but Cloud SQL has no public IP and requires the Cloud SQL connector (`connector_enforcement = REQUIRED`). A connection needs a client certificate issued to an identity with `roles/cloudsql.client`, which only the app's service account has. `scripts/prove.sh` checks all three: an app pod connects, an unlabelled pod in the namespace is blocked, and the instance requires the connector.

**Containers run locked down.** Every container runs as UID 1000 with a read-only root filesystem, no privilege escalation, no capabilities, and the `RuntimeDefault` seccomp profile. The app writes only to `emptyDir` volumes at `/tmp` and `/app/.next/cache`.

### CI/CD

GitHub Actions authenticates to Google Cloud through Workload Identity Federation. No service account key exists. `infra/bootstrap` creates the pool, a provider that accepts tokens only from this repository (by its numeric ID), and two service accounts:

| Account | Used by | Can |
| --- | --- | --- |
| `ci-plan` | every workflow in the repo, pull requests included | read the project (`roles/viewer`) and the Terraform state |
| `ci-deploy` | workflows running on `main` only | push to Artifact Registry, deploy to GKE (`roles/container.developer`), read the Terraform state |

A pull request's author controls the workflow file it runs, so pull requests get only the read-only account. The DB password is passed to Cloud SQL and Secret Manager through write-only arguments, so it is not in the Terraform state that `ci-plan` can read.

`.github/workflows/ci.yml` runs on pull requests:

- `pnpm lint` and `pnpm typecheck`.
- Builds both images locally and scans them with Trivy. The job fails on any HIGH or CRITICAL finding that has a fix. These images are never pushed. This scan gates the pull request, and `deploy.yml` scans the image it actually deploys.
- `helm lint --strict` and `helm template` with placeholder values.
- `terraform fmt -check`, `validate`, and `plan` on `infra/main`. The plan is posted as a PR comment.

`.github/workflows/deploy.yml` runs on every push to `main`, except a push that changes only Markdown files or only the release file. Markdown files are in `.dockerignore`, so a docs-only push has nothing to release, and the next code release deploys the latest `main`. It builds and scans in GitHub Actions, then asks Argo CD to sync that commit with the scanned digests. Argo CD is the only thing that changes the cluster. No workflow runs `helm upgrade`, and Helm's own release records were removed when Argo CD took over.

1. `make build` pushes `app` and `migrate` tagged with the short commit SHA and writes each pushed digest to `.build/<name>.ref` as `<repo>/<name>:<sha>@sha256:<digest>`.
2. Trivy scans those two refs, with the same HIGH/CRITICAL fixed-only rule as the PR scan. A finding fails the job before anything is released.
3. `make values` must reproduce the committed `values-production.yaml` from the Terraform outputs, so a release never runs against stale infrastructure names.
4. `scripts/release.sh pr` writes the release file `deploy/argocd/release/currencies.yaml`: the `currencies` Application pinned to this `main` commit for the chart and to the two scanned `tag@sha256` refs. It opens a PR with only that change through the GitHub App, turns on auto-merge, and waits until the PR merges after the six required checks.
5. Argo CD's root Application `releases` follows `deploy/argocd/release` on `main` and applies the new `currencies` Application, which renders the chart at the pinned commit and applies it in sync waves: the ServiceAccount, SecretProviderClass and NetworkPolicies, then the migration Job, then the Deployment and the rest (see [the wave table](#design-choices)). A failed migration stops the sync before the Deployment changes. The Application allows no sync retries, so the failure shows within a minute instead of after Argo CD's default 5 retries (about 9 minutes).
6. `scripts/release.sh wait` passes when Argo CD reports this commit Synced and Healthy, the sync operation Succeeded, and the Deployment runs the release's app digest. A failed sync fails the step at once; otherwise it times out after 10 minutes.
7. A smoke check needs 6 consecutive rounds, about 30 seconds, in which `/api/health` reports the new commit and the page shows `Bitcoin`. A response from an old pod that is still draining resets the count, so an old pod cannot pass the check for a broken release.
8. If the wait or the smoke check fails, `scripts/release.sh revert` opens another release PR that restores the previous version of the release file, chart commit included, and the job waits for Argo CD to run it. The revert takes one CI round, about 5 minutes, before Argo CD sees it.

**The deployed image is the scanned image.** The release pins both images by digest, so a re-pushed Artifact Registry tag cannot swap the image between the scan and the rollout. The chart revision is pinned to the same commit, so a chart change on `main` reaches the cluster only in a release whose images passed the scan. The Cloud SQL proxy image is pinned by digest in `values.yaml`.

**Why a bot PR into `main`.** Argo CD follows `main` only, and `main` takes changes only through a pull request with the six checks. Three ways were weighed:

| | Bot PR into `main` (chosen) | CI starts the sync | Deploy key bypasses `main`'s ruleset |
| --- | --- | --- | --- |
| How | after the scan, a GitHub App opens a PR that changes only the release file, auto-merged after the 6 checks; Argo CD applies it | after the scan, `deploy.yml` sets the digests on the Application and syncs the merge commit | `deploy.yml` pushes the release file straight to `main` |
| Release in Git | yes, one reviewed commit per release on `main` | no: it lives on the Application and in its sync history in the cluster | yes |
| Costs | a GitHub App, repo auto-merge, a second CI round per release (and per revert) | a lost cluster loses the release record | the key could push anything to `main` |
| Verdict | used | used while the App did not exist, then replaced | rejected |

The release file is the whole pinned Application, not only the digests. If Argo CD followed `main` for the chart and read only the digests from a file, every chart change would reach the cluster as soon as its PR merged, before the build and the scan, and a revert of the digests would not undo the chart. Pinning the chart commit in the same file keeps both in one release and one revert.

Merging a release PR does not start another deploy: `deploy.yml` ignores pushes that change only `deploy/argocd/release/`, and the run that opened the PR waits for Argo CD and checks the result. The same filter means a person's PR that edits only the release file is applied by Argo CD after review and the six checks, without `deploy.yml`'s wait, smoke check or revert; release through `deploy.yml` instead. The App can write contents and pull requests in this repository only. Its key is a secret of the `production` environment, which accepts `main` only, and the token it mints expires after an hour. The bot's PR still needs the six checks; the App cannot bypass the `main` ruleset.

**Why not Argo CD Image Updater.** It would let a controller in the cluster pick the image tag and write it back to Git. Here the image must be exactly the digest that CI scanned, and the chart must come from the same commit. A release written by the job that ran the scan keeps those two facts in one commit.

**Argo CD is private and small.** The Argo CD API server is a ClusterIP Service with no Ingress or Gateway. It has no local accounts: the `admin` user is off and its generated password is deleted, because the CI identity can read Secrets in `argocd` and Argo CD has more cluster permissions than CI. Inspect it with `kubectl -n argocd get applications` or `argocd --core`, which go through Kubernetes RBAC. Dex, notifications and ApplicationSets are off. Its pods request 250m CPU and 544 MiB memory in total (application controller 100m/256Mi, repo server 50m/128Mi, API server 50m/96Mi, Redis 50m/64Mi), which fits the two nodes' spare capacity. The `default` AppProject is emptied. The `releases` project may only create the `currencies` Application, and the `currencies` project may only deploy into the `currencies` namespace.

`terraform apply` is not in CI. Infrastructure changes are reviewed in the PR's plan comment and applied by hand with `make infra`.

**The repository is public.** Job logs and PR comments are public too, so:

- The plan step prints and posts only the summary: the resource addresses and the `Plan:` line. The full plan, which prints IDs such as the billing account, stays on the runner.
- A ruleset on `main` requires a pull request and all six `ci` checks. Nobody can push to `main` directly, and nobody can bypass the ruleset. The `production` environment accepts deployments from `main` only.
- Workflows from outside contributors wait for approval. Fork pull requests get no OIDC token, so they run `terraform fmt` and `validate` but skip the plan.
- No workflow uses `pull_request_target`. The default `GITHUB_TOKEN` is read-only, and Actions cannot approve pull requests.
- Secret scanning with push protection and Dependabot alerts are on.
- `.dockerignore` keeps the deploy identity's credential file (`gha-creds-*.json`) and `infra/` out of the build context.

#### Pinned dependencies

Every third-party artifact that a build, CI run, deploy or the cluster pulls is named by a commit SHA or content digest, or checked against a pinned hash, because a moved tag would run new code with the deploy account or in the cluster. `scripts/check-pins.sh` (the `pinned dependencies` check, required on `main`) fails a pull request that adds an action, image, chart, module or pnpm reference by tag.

| Artifact | Pinned by | Kept current by |
|---|---|---|
| GitHub Actions | commit SHA | Dependabot (`github-actions`) |
| Node base image, `# syntax` frontend | digest | Dependabot (`docker`, `/`) |
| Argo CD and Redis images in `deploy/argocd/values.yaml` | `tag@digest` | Dependabot (`docker`, `/deploy/argocd`) |
| Cloud SQL proxy image | `tag@digest` in the chart's `values.yaml` | Dependabot (`docker`, `/deploy/helm/currencies`) |
| Postgres in `docker-compose.yaml` | digest | Dependabot (`docker-compose`) |
| App and migrate images | digest, written by the release | each release |
| Argo CD Helm chart | OCI digest in the `Makefile`; helm refuses a mismatch | `pins` workflow |
| GKE Terraform module | git commit (`?ref=<sha>`) | `pins` workflow |
| Terraform providers | hashes in `.terraform.lock.hcl` | `terraform init -upgrade` by hand |
| npm packages | integrity hashes in `pnpm-lock.yaml` | by hand |
| pnpm | `packageManager` with its sha512; corepack checks it in the Dockerfile and in CI | `pins` workflow; `corepack use pnpm@<version>` |
| terraform and helm CLIs in CI | SHA-256 of the binary, checked by `scripts/verify-tools.sh` | `pins` workflow |
| BuildKit in CI | digest in `driver-opts` | `pins` workflow |
| gcloud SDK in CI | exact version | `pins` workflow |
| Node in CI (`.nvmrc`) | exact version | `pins` workflow |

Dependabot cannot bump a chart in a Makefile, a SHA-pinned module or `packageManager`, so the weekly `pins` workflow (`scripts/outdated-pins.sh`) compares those with their latest release and fails, which emails the repo owner, while any is behind.

Accepted exceptions:

- **The GitHub runner image** (`ubuntu-24.04`) is GitHub's and cannot be pinned. Every tool the jobs rely on for a release is installed and pinned in the job.
- **The gcloud SDK** is pinned to an exact version but not a hash: setup-gcloud has no checksum input. It downloads over HTTPS from `dl.google.com`.
- **Node for lint and typecheck** comes from setup-node, which checks no hash. That job only reads code; the shipped images use the digest-pinned base.
- **Trivy's vulnerability databases** are fetched fresh on purpose: a pinned database would miss new CVEs. The Trivy binary is pinned by the action's SHA and checked against its release checksums.
- **GKE node images and Cloud SQL's Postgres minor version** are managed by Google with the release channel and maintenance window.

**The base image is pinned too.** The Dockerfile names `node:22.23-alpine@sha256:…` once, in a `node-alpine` stage that the build and runtime stages both start from. The `# syntax` line pins the Dockerfile frontend (`docker/dockerfile:1.29@sha256:…`) the same way. A moved upstream tag therefore changes nothing until a pull request changes the digest. The runtime stage has no `apk upgrade`. On the pinned base it changed 0 of 19 packages, and Trivy found 0 OS vulnerabilities of any severity with or without it. Without it, rebuilding a commit gives the same packages. Alpine fixes arrive with a new node digest instead. `.github/dependabot.yml` checks the Dockerfile and the workflow actions weekly and opens a pull request for each new digest or action SHA. That pull request runs the CI image scan like any other.

### Observability

Cloud Monitoring watches the app with the metrics GKE, the load balancer and Cloud SQL report for free. There is no Managed Prometheus and no extra agent. `infra/main/monitoring.tf` defines everything. Alerts email the notification channel named `currencies-oncall`, which is created by hand in the console so that no address is in this public repository; Terraform looks it up by name.

| Alert | Fires when | Why this threshold | Look first at |
| --- | --- | --- | --- |
| `/api/health` failing | the uptime check (USA, Europe, Asia-Pacific, every minute) fails from 2+ regions for 5 minutes | one region failing is usually the checker's network, not the site | pods, the Argo CD Application, the latest deploy run |
| load balancer 5xx > 5% | 5xx responses are over 5% of requests for 5 minutes | a draining pod or a blip stays well under it | app error logs in Logs Explorer, a release in progress |
| app container restarting | more than 3 restarts of the `app` container in 15 minutes | one restart heals itself; a crash loop does not | `kubectl describe pod` for OOMKilled or the exit code of the last crash |
| Cloud SQL CPU > 80% | for 10 minutes | `db-f1-micro` is shared-core; sustained 80% means queries queue | Query insights |
| Cloud SQL disk > 80% | for 10 minutes | the 10 GiB disk can grow but never shrink, so act early | table sizes and WAL |
| Cloud SQL connections > 16 | for 10 minutes | the app role has 20 usable connections, and the pools need 17 at HPA max | pod count and `dbPoolMax` |

Each alert's documentation field repeats the "look first at" column, so it arrives in the email.

The `currencies` dashboard shows LB requests by response class, the 5xx ratio and p95 latency, app CPU and memory as a share of their limits, the number of app pods (the HPA's replicas; the HPA's own metrics need kube-state-metrics, which needs Managed Prometheus), and Cloud SQL CPU and connections. Logs from every pod are already in Cloud Logging.

### What a real production setup would add

- A required reviewer on pull requests and on the `production` environment. With one maintainer, a required review would block every merge.
- A real domain in Cloud DNS instead of `sslip.io`.
- A Cloud Armor policy on the load balancer.
- Binary Authorization, so the cluster runs only signed images.
- A Cloud SQL tier with an SLA. `db-f1-micro` is shared-core and has none.
- Deletion protection on the cluster and the database. Both are off here so `make destroy` works.
- IAM database authentication instead of a password, and secret rotation.
- SLOs with error budgets, paging (not only email), and app-level metrics such as requests per route and DB pool use.
- Restore drills for the backups and point-in-time recovery.
- A staging environment on its own cluster and database, with releases that promote only digests that passed staging. Here it would roughly double the cost.
- External Secrets Operator, once secrets come from more than one backend or an app needs them as environment variables. It copies values into Kubernetes Secrets, so with one secret the CSI add-on stays simpler and keeps the password out of the Kubernetes API.

## Cost

The estimated total is about $128 a month in `us-central1`.

| Item | Monthly cost |
| --- | --- |
| 2 `e2-custom-2-4096` nodes (2 vCPU, 4 GB) with 30 GB `pd-standard` boot disks | about $87 |
| Cloud SQL HA `db-f1-micro`, 10 GiB SSD, and backups | about $18.80 |
| Global load balancer forwarding rule | $18.25 |
| Cloud NAT: gateway at $0.0014 per node-hour, one in-use external IP at $0.005 an hour, and $0.045/GB processed | about $6 (Argo CD's Git polling is a few MB a day) |
| GKE cluster management fee | $0 (the free tier credit covers one zonal cluster) |
| Artifact Registry storage | about $0.10 |
| Cloud Monitoring: one uptime check from 3 regions (~131,000 runs a month, under the 1 million free), 6 alert policies, 1 dashboard | $0; alerting is not billed before September 2027, then about $2 a month (6 metric references at $0.35; uptime alerts are free) |
| Everything else | within free tiers |

Terraform creates a monthly budget of about $125 on the project. It counts usage before credits (`EXCLUDE_ALL_CREDITS`), so it alerts on real usage while free-trial credit pays the bill. The amount is 180,000 KRW, because a budget must use the billing account's currency. It alerts the billing account's IAM recipients at 50%, 90%, and 100%.

To stop all charges, run `make destroy`.

**Why Standard and not Autopilot.** The first version ran on Autopilot, where the two app pods cost about $12 a month. It could not spread across zones on this project: a free-trial billing account has a 250 GB regional SSD quota that cannot be raised, Autopilot put the GKE system pods on its own node with a ~200 GB boot disk, and it then refused to create a node in a second zone. Standard lets us choose two small nodes with `pd-standard` boot disks, which use no SSD quota.

**Why 2 vCPU nodes and not `e2-medium`.** An `e2-medium` node has 940m of allocatable CPU, and the GKE system pods request 630m to 940m of it. When zone f was drained, the system pods moved to the zone c node and preempted the app pod there, so the app had no pods for about three minutes. Two-vCPU nodes leave about 1 vCPU free on each node, enough to take the other zone's system pods and still keep the app pod. On a paid account with a raised quota, Autopilot would be the cheaper choice for an app this small.
