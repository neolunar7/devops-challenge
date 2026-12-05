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
