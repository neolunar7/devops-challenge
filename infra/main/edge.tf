resource "google_compute_global_address" "ingress" {
  name = "currencies-ip"

  depends_on = [google_project_service.apis]
}

locals {
  hostname = "${replace(google_compute_global_address.ingress.address, ".", "-")}.sslip.io"
}

# No dns_authorizations: Google authorizes the domain through the load
# balancer once the hostname resolves to the IP above and the Gateway serves it.
resource "google_certificate_manager_certificate" "currencies" {
  name = "currencies-cert"

  managed {
    domains = [local.hostname]
  }

  depends_on = [google_project_service.apis]
}

resource "google_certificate_manager_certificate_map" "currencies" {
  name = "currencies-certmap"

  depends_on = [google_project_service.apis]
}

resource "google_certificate_manager_certificate_map_entry" "currencies" {
  name         = "currencies-cert-entry"
  map          = google_certificate_manager_certificate_map.currencies.name
  hostname     = local.hostname
  certificates = [google_certificate_manager_certificate.currencies.id]
}
