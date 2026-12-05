terraform {
  required_version = "~> 1.15"

  backend "gcs" {
    bucket = "moonpay-challenge-pc-tfstate"
    prefix = "main"
  }

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
  }
}

# The Billing Budgets API rejects user ADC calls without a quota project,
# so every call is billed to this project.
provider "google" {
  project               = var.project_id
  region                = var.region
  user_project_override = true
  billing_project       = var.project_id
}
