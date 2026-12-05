# Cloud SQL blocks reusing a deleted instance's name for up to a week, so a
# destroy-and-rebuild needs a fresh name each time.
resource "random_id" "sql_suffix" {
  byte_length = 3
}

resource "google_sql_database_instance" "currencies" {
  name                = "currencies-pg-${random_id.sql_suffix.hex}"
  region              = var.region
  database_version    = "POSTGRES_17"
  deletion_protection = false

  settings {
    # Postgres 16+ defaults to ENTERPRISE_PLUS, which rejects shared-core tiers.
    edition               = "ENTERPRISE"
    tier                  = "db-f1-micro"
    availability_type     = "REGIONAL"
    disk_type             = "PD_SSD"
    disk_size             = 10
    connector_enforcement = "REQUIRED"

    ip_configuration {
      ipv4_enabled       = false
      private_network    = google_compute_network.currencies.id
      allocated_ip_range = google_compute_global_address.psa.name
    }

    backup_configuration {
      enabled                        = true
      point_in_time_recovery_enabled = true
    }
  }

  depends_on = [google_service_networking_connection.psa]
}

resource "google_sql_database" "currencies" {
  name     = "currencies"
  instance = google_sql_database_instance.currencies.name
}

resource "random_password" "db" {
  length  = 32
  special = false
}

resource "google_sql_user" "app" {
  name     = "app"
  instance = google_sql_database_instance.currencies.name
  password = random_password.db.result

  # Postgres refuses to drop a role that owns tables (Prisma migrations
  # create them as `app`); the instance delete removes it anyway.
  deletion_policy = "ABANDON"
}
