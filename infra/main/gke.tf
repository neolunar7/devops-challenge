# GKE Standard, zonal control plane, nodes in two zones, built with the
# official terraform-google-modules/kubernetes-engine private-cluster module.
#
# Why not Autopilot: on a free-trial billing account the regional SSD quota is
# 250 GB and cannot be raised. Autopilot put the GKE system pods on its own
# ~200 GB-boot-disk node and then refused to add a node in a second zone, so
# zone HA was impossible. Standard lets us pick the machines and their disks:
# small e2 nodes with pd-standard boot disks, which use no SSD quota at all.
#
# Zonal control plane: the GKE free-tier credit covers one zonal (or Autopilot)
# cluster; a regional Standard control plane would cost $73/month. Losing the
# control-plane zone stops changes to the cluster, not the running app.

locals {
  cluster_zone = "${var.region}-c"
  node_zones   = ["${var.region}-c", "${var.region}-f"] # Cloud SQL primary/standby are in f/c too
}

# Our own node SA instead of the module's: the module's would also get
# roles/storage.objectViewer, which the nodes don't need.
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

module "gke" {
  # v47.1.0, by commit: a registry version is a git tag, which can move.
  source = "git::https://github.com/terraform-google-modules/terraform-google-kubernetes-engine.git//modules/private-cluster?ref=5b11fc68e2c1708928cd2abc05c12ba65a6c4026"

  project_id          = var.project_id
  name                = "currencies"
  regional            = false
  zones               = [local.cluster_zone]
  deletion_protection = false

  network           = google_compute_network.currencies.name
  subnetwork        = google_compute_subnetwork.currencies.name
  ip_range_pods     = "pods"
  ip_range_services = "services"

  # Dataplane V2 (Cilium) enforces NetworkPolicy; the Calico add-on stays off.
  datapath_provider = "ADVANCED_DATAPATH"
  network_policy    = false

  identity_namespace = "enabled"
  node_metadata      = "GKE_METADATA"

  # Nodes and the IP endpoint are private; kubectl goes through the
  # DNS endpoint (IAM-authenticated), so no bastion and no public IP.
  enable_private_nodes            = true
  enable_private_endpoint         = true
  gcp_public_cidrs_access_enabled = false
  dns_allow_external_traffic      = true

  # NodeLocal DNSCache: a DNS cache on every node. Both kube-dns replicas can
  # land in one zone; without this, losing that zone leaves the other zone's
  # pods unable to resolve sqladmin.googleapis.com, and the Cloud SQL proxy
  # fails once its certificate expires. External names go from the node cache
  # straight to the metadata server, not through kube-dns.
  dns_cache = true

  release_channel             = "REGULAR"
  gateway_api_channel         = "CHANNEL_STANDARD"
  enable_secret_manager_addon = true

  # Managed Prometheus is billed per sample; system metrics stay on (free).
  monitoring_enabled_components        = ["SYSTEM_COMPONENTS"]
  monitoring_enable_managed_prometheus = false

  create_service_account   = false
  service_account          = google_service_account.nodes.email
  remove_default_node_pool = true

  node_pools = [{
    name           = "default"
    node_locations = join(",", local.node_zones)
    # 2 vCPU / 4 GB. e2-medium (940m allocatable) was too small: GKE system
    # pods alone request 630-940m per node, so on a zone loss the displaced
    # system-critical pods preempted the app pod in the other zone. This shape
    # leaves ~1 vCPU free per node to absorb them (N+1 per zone).
    machine_type = "e2-custom-2-4096"
    disk_type    = "pd-standard"
    disk_size_gb = 30
    image_type   = "COS_CONTAINERD"
    # One node per zone; the autoscaler may add one more per zone for HPA
    # scale-out or a rolling update's surge pod.
    initial_node_count          = 1
    min_count                   = 1
    max_count                   = 2
    auto_repair                 = true
    auto_upgrade                = true
    enable_secure_boot          = true
    enable_integrity_monitoring = true
  }]

  depends_on = [google_project_service.apis, google_project_iam_member.nodes]
}
