resource "google_container_cluster" "currencies" {
  name     = "currencies"
  location = var.region

  enable_autopilot    = true
  deletion_protection = false

  network    = google_compute_network.currencies.id
  subnetwork = google_compute_subnetwork.currencies.id

  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  # Nodes and the IP endpoint are private; kubectl goes through the
  # DNS endpoint (IAM-authenticated), so no bastion and no public IP.
  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = true
  }

  # Required once the private endpoint is on. No CIDRs listed, so nothing
  # reaches the IP endpoint from outside; kubectl uses the DNS endpoint.
  master_authorized_networks_config {
    gcp_public_cidrs_access_enabled = false
  }

  control_plane_endpoints_config {
    dns_endpoint_config {
      allow_external_traffic = true
    }
  }

  release_channel {
    channel = "REGULAR"
  }

  gateway_api_config {
    channel = "CHANNEL_STANDARD"
  }

  secret_manager_config {
    enabled = true
  }

  depends_on = [google_project_service.apis]
}
