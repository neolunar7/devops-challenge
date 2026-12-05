output "project_id" {
  value = var.project_id
}

output "region" {
  value = var.region
}

output "cluster_location" {
  value = google_container_cluster.currencies.location
}

output "cluster_name" {
  value = google_container_cluster.currencies.name
}

output "artifact_repo" {
  value = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.currencies.repository_id}"
}

output "app_gsa_email" {
  value = google_service_account.app.email
}

output "cloudsql_connection_name" {
  value = google_sql_database_instance.currencies.connection_name
}

output "db_url_secret" {
  value = "projects/${var.project_id}/secrets/${google_secret_manager_secret.db_url.secret_id}/versions/latest"
}

output "static_ip_name" {
  value = google_compute_global_address.ingress.name
}

output "hostname" {
  value = local.hostname
}

output "certmap_name" {
  value = google_certificate_manager_certificate_map.currencies.name
}

output "psa_cidr" {
  value = "${google_compute_global_address.psa.address}/${google_compute_global_address.psa.prefix_length}"
}
