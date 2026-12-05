resource "google_service_account" "app" {
  account_id   = "currencies-app"
  display_name = "currencies app (GKE Workload Identity)"

  depends_on = [google_project_service.apis]
}

resource "google_project_iam_member" "app_cloudsql_client" {
  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = google_service_account.app.member
}

# The KSA impersonates the GSA. The identity pool exists only once the
# cluster does, hence the explicit dependency.
resource "google_service_account_iam_member" "app_workload_identity" {
  service_account_id = google_service_account.app.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[${local.k8s_namespace}/${local.k8s_sa}]"

  depends_on = [module.gke]
}

resource "google_secret_manager_secret" "db_url" {
  secret_id = "currencies-db-url"

  replication {
    auto {}
  }

  depends_on = [google_project_service.apis]
}

# The app reaches Postgres through the Cloud SQL Auth Proxy sidecar on localhost.
resource "google_secret_manager_secret_version" "db_url" {
  secret                 = google_secret_manager_secret.db_url.id
  secret_data_wo         = "postgresql://${google_sql_user.app.name}:${ephemeral.random_password.db.result}@127.0.0.1:5432/${google_sql_database.currencies.name}?schema=public"
  secret_data_wo_version = local.db_password_version
}

# Readers of the secret: the GSA, and the KSA as a direct Workload Identity
# principal (the GKE Secret Manager CSI provider may authenticate as either).
resource "google_secret_manager_secret_iam_member" "db_url" {
  for_each = {
    gsa = google_service_account.app.member
    ksa = "principal://iam.googleapis.com/projects/${data.google_project.this.number}/locations/global/workloadIdentityPools/${var.project_id}.svc.id.goog/subject/ns/${local.k8s_namespace}/sa/${local.k8s_sa}"
  }

  secret_id = google_secret_manager_secret.db_url.id
  role      = "roles/secretmanager.secretAccessor"
  member    = each.value

  depends_on = [module.gke]
}
