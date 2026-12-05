resource "google_compute_network" "currencies" {
  name                    = "currencies"
  auto_create_subnetworks = false

  depends_on = [google_project_service.apis]
}

# Private nodes have no external IP and there is no Cloud NAT, so Private
# Google Access is how they reach Artifact Registry and Google APIs.
resource "google_compute_subnetwork" "currencies" {
  name                     = "currencies-${var.region}"
  region                   = var.region
  network                  = google_compute_network.currencies.id
  ip_cidr_range            = "10.0.0.0/20"
  private_ip_google_access = true

  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = "10.16.0.0/14"
  }

  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = "10.20.0.0/20"
  }
}

# Private services access range: Cloud SQL's private IP comes from here.
resource "google_compute_global_address" "psa" {
  name          = "currencies-psa"
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  address       = "10.30.0.0"
  prefix_length = 20
  network       = google_compute_network.currencies.id
}

resource "google_service_networking_connection" "psa" {
  network                 = google_compute_network.currencies.id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.psa.name]

  # Cloud SQL keeps the peering busy for a while after the instance is
  # deleted; drop the peering so `terraform destroy` can delete the VPC.
  deletion_policy = "REMOVE_PEERING"
}
