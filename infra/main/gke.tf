# GKE Standard, zonal control plane, nodes in two zones.
#
# Why not Autopilot: on a free-trial billing account the regional SSD quota is
# 250 GB and cannot be raised. Autopilot put the GKE system pods on its own
# ~200 GB-boot-disk node and then refused to add a node in a second zone, so
# zone HA was impossible. Standard lets us pick the machines and their disks:
# two small e2 nodes (2 vCPU / 4 GB, like 2x t4g.medium) with pd-standard boot
# disks, which use no SSD quota at all.
#
# Zonal control plane: the GKE free-tier credit covers one zonal (or Autopilot)
# cluster; a regional Standard control plane would cost $73/month. Losing the
# control-plane zone stops changes to the cluster, not the running app.

locals {
  cluster_zone = "${var.region}-c"
  node_zones   = ["${var.region}-c", "${var.region}-f"] # Cloud SQL primary/standby are in f/c too
}

resource "google_service_account" "nodes" {
  account_id   = "currencies-nodes"
  display_name = "GKE node service account (least privilege)"
}

resource "google_project_iam_member" "nodes" {
  for_each = toset([
    "roles/logging.logWriter",
    "roles/monitoring.metricWriter",
    "roles/monitoring.viewer",
    "roles/stackdriver.resourceMetadata.writer",
    "roles/artifactregistry.reader",
  ])
  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.nodes.email}"
}

resource "google_container_cluster" "currencies" {
  name                = "currencies"
  location            = local.cluster_zone
  deletion_protection = false

  network    = google_compute_network.currencies.id
  subnetwork = google_compute_subnetwork.currencies.id

  # No default node pool; the node pool below is the only one.
  initial_node_count = 0

  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  # Dataplane V2 (Cilium) enforces NetworkPolicy.
  datapath_provider = "ADVANCED_DATAPATH"

  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  # Nodes and the IP endpoint are private; kubectl goes through the
  # DNS endpoint (IAM-authenticated), so no bastion and no public IP.
  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = true
  }

  # Required once the private endpoint is on. No CIDRs listed, so nothing
  # reaches the IP endpoint from outside.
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

  # Managed Prometheus is billed per sample; system metrics stay on (free).
  monitoring_config {
    enable_components = ["SYSTEM_COMPONENTS"]
    managed_prometheus {
      enabled = false
    }
  }

  depends_on = [google_project_service.apis]
}

resource "google_container_node_pool" "default" {
  name           = "default"
  cluster        = google_container_cluster.currencies.id
  node_locations = local.node_zones

  # One node per zone; the autoscaler may add one more per zone for HPA
  # scale-out or a rolling update's surge pod.
  initial_node_count = 1
  autoscaling {
    min_node_count = 1
    max_node_count = 2
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  node_config {
    # 2 dedicated vCPU / 4 GB. e2-medium (940m allocatable) was too small: GKE
    # system pods alone request 630-940m per node, so on a zone loss the
    # displaced system-critical pods preempted the app pod in the other zone.
    # This shape leaves ~1 vCPU free per node to absorb them (N+1 per zone).
    machine_type    = "e2-custom-2-4096"
    disk_type       = "pd-standard"
    disk_size_gb    = 30
    image_type      = "COS_CONTAINERD"
    service_account = google_service_account.nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]

    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }
  }

  depends_on = [google_project_iam_member.nodes]
}
