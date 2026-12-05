resource "google_artifact_registry_repository" "currencies" {
  repository_id = "currencies"
  location      = var.region
  format        = "DOCKER"

  # KEEP wins over DELETE: every version is deleted except the 5 most
  # recent of each image (app, migrate).
  cleanup_policy_dry_run = false

  cleanup_policies {
    id     = "delete-all"
    action = "DELETE"
    condition {
      tag_state = "ANY"
    }
  }

  cleanup_policies {
    id     = "keep-5-most-recent"
    action = "KEEP"
    most_recent_versions {
      keep_count = 5
    }
  }

  depends_on = [google_project_service.apis]
}
