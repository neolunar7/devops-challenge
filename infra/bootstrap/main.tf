# Creates the GCS bucket that holds infra/main's remote state.
# Runs once with local state (terraform.tfstate here, gitignored).

terraform {
  required_version = "~> 1.15"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
  }
}

variable "project_id" {
  type    = string
  default = "moonpay-challenge-pc"
}

variable "region" {
  type    = string
  default = "us-central1"
}

provider "google" {
  project = var.project_id
  region  = var.region
}

resource "google_storage_bucket" "tfstate" {
  name                        = "${var.project_id}-tfstate"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  versioning {
    enabled = true
  }
}

# infra/main reads the project (number, billing account) at plan time, before
# it could enable this API itself, so it is enabled here.
resource "google_project_service" "cloudresourcemanager" {
  service            = "cloudresourcemanager.googleapis.com"
  disable_on_destroy = false
}

output "state_bucket" {
  value = google_storage_bucket.tfstate.name
}

# ---------------------------------------------------------------------------
# GitHub Actions identity (Workload Identity Federation, no SA keys).
#
# Lives here, not in infra/main, so `make destroy` keeps it: a deleted pool ID
# cannot be reused for 30 days, and CI must survive a rebuild of the stack.
# ---------------------------------------------------------------------------

variable "github_repository" {
  type    = string
  default = "neolunar7/devops-challenge"
}

# Numeric ID of the repository. Unlike the name, it never changes, so a
# deleted-and-recreated repo with the same name cannot use this pool.
variable "github_repository_id" {
  type    = string
  default = "1484402071"
}

resource "google_project_service" "ci" {
  for_each           = toset(["iam.googleapis.com", "iamcredentials.googleapis.com", "sts.googleapis.com"])
  service            = each.value
  disable_on_destroy = false
}

resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "github"
  display_name              = "GitHub Actions"
  depends_on                = [google_project_service.ci]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  display_name                       = "GitHub OIDC"

  attribute_mapping = {
    "google.subject"          = "assertion.sub"
    "attribute.repository"    = "assertion.repository"
    "attribute.repository_id" = "assertion.repository_id"
    # A flag instead of the raw ref, so the IAM member below has no slashes.
    "attribute.main_branch" = "assertion.ref == 'refs/heads/main' ? 'true' : 'false'"
  }
  # Tokens from any other repository are rejected before any IAM check.
  attribute_condition = "assertion.repository_id == '${var.github_repository_id}'"

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

locals {
  pool = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}"
}

# ci-plan: read-only. Any workflow in the repo may use it, including pull
# requests, whose workflow code the PR author controls. So it gets nothing
# that writes, and the main stack keeps no secret in its state.
resource "google_service_account" "ci_plan" {
  account_id   = "ci-plan"
  display_name = "GitHub Actions: terraform plan (read-only)"
}

resource "google_project_iam_member" "ci_plan" {
  for_each = toset([
    "roles/viewer",
    # The provider bills API calls to the project (user_project_override).
    "roles/serviceusage.serviceUsageConsumer",
  ])
  project = var.project_id
  role    = each.value
  member  = google_service_account.ci_plan.member
}

resource "google_service_account_iam_member" "ci_plan_wif" {
  service_account_id = google_service_account.ci_plan.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "${local.pool}/attribute.repository_id/${var.github_repository_id}"
}

# ci-deploy: pushes images and runs helm. Only workflows running on the main
# branch can use it; a pull request's token has ref refs/pull/<n>/merge.
resource "google_service_account" "ci_deploy" {
  account_id   = "ci-deploy"
  display_name = "GitHub Actions: build and deploy (main only)"
}

resource "google_project_iam_member" "ci_deploy" {
  for_each = toset([
    "roles/artifactregistry.writer",
    "roles/container.developer",
  ])
  project = var.project_id
  role    = each.value
  member  = google_service_account.ci_deploy.member
}

resource "google_service_account_iam_member" "ci_deploy_wif" {
  service_account_id = google_service_account.ci_deploy.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "${local.pool}/attribute.main_branch/true"
}

# Both read infra/main's state: plan needs it, and `make deploy` reads its outputs.
resource "google_storage_bucket_iam_member" "ci_state_read" {
  for_each = {
    plan   = google_service_account.ci_plan.member
    deploy = google_service_account.ci_deploy.member
  }
  bucket = google_storage_bucket.tfstate.name
  role   = "roles/storage.objectViewer"
  member = each.value
}

output "workload_identity_provider" {
  value = google_iam_workload_identity_pool_provider.github.name
}

output "ci_plan_sa" {
  value = google_service_account.ci_plan.email
}

output "ci_deploy_sa" {
  value = google_service_account.ci_deploy.email
}
