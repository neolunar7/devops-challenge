variable "project_id" {
  type    = string
  default = "moonpay-challenge-pc"
}

variable "region" {
  type    = string
  default = "us-central1"
}

data "google_project" "this" {
  project_id = var.project_id
}

locals {
  apis = toset([
    "artifactregistry.googleapis.com",
    "billingbudgets.googleapis.com",
    "certificatemanager.googleapis.com",
    "compute.googleapis.com",
    "container.googleapis.com",
    "iam.googleapis.com",
    "secretmanager.googleapis.com",
    "servicenetworking.googleapis.com",
    "sqladmin.googleapis.com",
  ])

  # Kubernetes identity of the app pods (namespace currencies, KSA currencies-app).
  k8s_namespace = "currencies"
  k8s_sa        = "currencies-app"
}

resource "google_project_service" "apis" {
  for_each           = local.apis
  service            = each.value
  disable_on_destroy = false
}
