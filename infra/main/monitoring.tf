# Minimal observability: one uptime check, five alert policies and one
# dashboard, all on metrics GKE, the load balancer and Cloud SQL report for
# free. No Managed Prometheus and no agents.
#
# Alerts go to an email channel created by hand in the console with the
# display name below, so no address is committed to this public repo.
data "google_monitoring_notification_channel" "oncall" {
  display_name = "currencies-oncall"
}

locals {
  sql_database_id = "${var.project_id}:${google_sql_database_instance.currencies.name}"
  oncall          = [data.google_monitoring_notification_channel.oncall.name]
}

resource "google_monitoring_uptime_check_config" "health" {
  display_name     = "currencies /api/health"
  timeout          = "10s"
  period           = "60s"
  selected_regions = ["USA", "EUROPE", "ASIA_PACIFIC"]

  http_check {
    path         = "/api/health"
    port         = 443
    use_ssl      = true
    validate_ssl = true
  }

  monitored_resource {
    type   = "uptime_url"
    labels = { project_id = var.project_id, host = local.hostname }
  }
}

resource "google_monitoring_alert_policy" "uptime" {
  display_name = "currencies: /api/health failing"
  combiner     = "OR"
  conditions {
    display_name = "check fails from 2+ regions for 5 min"
    condition_threshold {
      filter          = "metric.type=\"monitoring.googleapis.com/uptime_check/check_passed\" AND metric.label.check_id=\"${google_monitoring_uptime_check_config.health.uptime_check_id}\" AND resource.type=\"uptime_url\""
      comparison      = "COMPARISON_GT"
      threshold_value = 1
      duration        = "300s"
      aggregations {
        alignment_period     = "1200s"
        per_series_aligner   = "ALIGN_NEXT_OLDER"
        cross_series_reducer = "REDUCE_COUNT_FALSE"
        group_by_fields      = ["resource.label.*"]
      }
    }
  }
  notification_channels = local.oncall
  documentation {
    mime_type = "text/markdown"
    content   = "The site is down from several regions. Check `kubectl -n currencies get pods` and the Argo CD app (`kubectl -n argocd get application currencies`), then the latest deploy run."
  }
}

resource "google_monitoring_alert_policy" "lb_5xx" {
  display_name = "currencies: load balancer 5xx > 5%"
  combiner     = "OR"
  conditions {
    display_name = "5xx ratio > 5% for 5 min"
    condition_threshold {
      filter             = "metric.type=\"loadbalancing.googleapis.com/https/request_count\" AND resource.type=\"https_lb_rule\" AND metric.label.response_code_class=\"500\""
      denominator_filter = "metric.type=\"loadbalancing.googleapis.com/https/request_count\" AND resource.type=\"https_lb_rule\""
      comparison         = "COMPARISON_GT"
      threshold_value    = 0.05
      duration           = "300s"
      aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_RATE"
        cross_series_reducer = "REDUCE_SUM"
      }
      denominator_aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_RATE"
        cross_series_reducer = "REDUCE_SUM"
      }
    }
  }
  notification_channels = local.oncall
  documentation {
    mime_type = "text/markdown"
    content   = "Users get errors. Check the app logs in Logs Explorer (`resource.type=\"k8s_container\" resource.labels.namespace_name=\"currencies\" severity>=ERROR`) and whether a release is rolling out."
  }
}

resource "google_monitoring_alert_policy" "restarts" {
  display_name = "currencies: app container restarting"
  combiner     = "OR"
  conditions {
    display_name = "more than 3 restarts in 15 min"
    condition_threshold {
      filter          = "metric.type=\"kubernetes.io/container/restart_count\" AND resource.type=\"k8s_container\" AND resource.label.namespace_name=\"currencies\" AND resource.label.container_name=\"app\""
      comparison      = "COMPARISON_GT"
      threshold_value = 3
      duration        = "0s"
      aggregations {
        alignment_period     = "900s"
        per_series_aligner   = "ALIGN_DELTA"
        cross_series_reducer = "REDUCE_SUM"
      }
    }
  }
  notification_channels = local.oncall
  documentation {
    mime_type = "text/markdown"
    content   = "Pods are crash-looping. Run `kubectl -n currencies describe pod -l app.kubernetes.io/component=app` for the last state (OOMKilled, probe failure) and read the previous container's logs."
  }
}

# Cloud SQL alerts share a shape: one metric over 10 minutes against a limit.
locals {
  sql_alerts = {
    cpu = {
      name      = "Cloud SQL CPU > 80%"
      metric    = "cloudsql.googleapis.com/database/cpu/utilization"
      threshold = 0.8
      reducer   = "REDUCE_MAX"
      doc       = "db-f1-micro is a shared-core tier. Check Query insights for a slow query, then whether traffic grew; the next step is a bigger tier."
    }
    disk = {
      name      = "Cloud SQL disk > 80%"
      metric    = "cloudsql.googleapis.com/database/disk/utilization"
      threshold = 0.8
      reducer   = "REDUCE_MAX"
      doc       = "The 10 GiB disk is filling. Check table sizes and WAL; raise disk_size in sql.tf (it can grow, never shrink)."
    }
    connections = {
      name      = "Cloud SQL connections > 16 of 20"
      metric    = "cloudsql.googleapis.com/database/postgresql/num_backends"
      threshold = 16
      reducer   = "REDUCE_SUM"
      doc       = "The app role has 20 usable connections; at HPA max the pools need 17. Check pod count (HPA) and dbPoolMax in the chart values before raising either."
    }
  }
}

resource "google_monitoring_alert_policy" "sql" {
  for_each     = local.sql_alerts
  display_name = "currencies: ${each.value.name}"
  combiner     = "OR"
  conditions {
    display_name = "${each.value.name} for 10 min"
    condition_threshold {
      filter          = "metric.type=\"${each.value.metric}\" AND resource.type=\"cloudsql_database\" AND resource.label.database_id=\"${local.sql_database_id}\""
      comparison      = "COMPARISON_GT"
      threshold_value = each.value.threshold
      duration        = "600s"
      aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_MEAN"
        cross_series_reducer = each.value.reducer
      }
    }
  }
  notification_channels = local.oncall
  documentation {
    mime_type = "text/markdown"
    content   = each.value.doc
  }
}

resource "google_monitoring_dashboard" "currencies" {
  dashboard_json = jsonencode({
    displayName = "currencies"
    mosaicLayout = {
      columns = 12
      tiles = [for i, w in [
        {
          title = "LB requests/s by response class"
          ts = {
            filter      = "metric.type=\"loadbalancing.googleapis.com/https/request_count\" resource.type=\"https_lb_rule\""
            aligner     = "ALIGN_RATE"
            reducer     = "REDUCE_SUM"
            groupBy     = ["metric.label.response_code_class"]
            denominator = null
          }
        },
        {
          title = "LB 5xx ratio"
          ts = {
            filter      = "metric.type=\"loadbalancing.googleapis.com/https/request_count\" resource.type=\"https_lb_rule\" metric.label.response_code_class=\"500\""
            aligner     = "ALIGN_RATE"
            reducer     = "REDUCE_SUM"
            groupBy     = []
            denominator = "metric.type=\"loadbalancing.googleapis.com/https/request_count\" resource.type=\"https_lb_rule\""
          }
        },
        {
          title = "LB p95 latency (ms)"
          ts = {
            filter      = "metric.type=\"loadbalancing.googleapis.com/https/total_latencies\" resource.type=\"https_lb_rule\""
            aligner     = "ALIGN_DELTA"
            reducer     = "REDUCE_PERCENTILE_95"
            groupBy     = []
            denominator = null
          }
        },
        {
          title = "App CPU, share of limit"
          ts = {
            filter      = "metric.type=\"kubernetes.io/container/cpu/limit_utilization\" resource.type=\"k8s_container\" resource.label.namespace_name=\"currencies\" resource.label.container_name=\"app\""
            aligner     = "ALIGN_MEAN"
            reducer     = null
            groupBy     = []
            denominator = null
          }
        },
        {
          title = "App memory, share of limit"
          ts = {
            filter      = "metric.type=\"kubernetes.io/container/memory/limit_utilization\" resource.type=\"k8s_container\" resource.label.namespace_name=\"currencies\" resource.label.container_name=\"app\""
            aligner     = "ALIGN_MAX"
            reducer     = null
            groupBy     = []
            denominator = null
          }
        },
        {
          # HPA metrics need kube-state-metrics (Managed Prometheus); the count
          # of running app containers shows the same replica count for free.
          title = "App pods (HPA replicas)"
          ts = {
            filter      = "metric.type=\"kubernetes.io/container/uptime\" resource.type=\"k8s_container\" resource.label.namespace_name=\"currencies\" resource.label.container_name=\"app\""
            aligner     = "ALIGN_MEAN"
            reducer     = "REDUCE_COUNT"
            groupBy     = []
            denominator = null
          }
        },
        {
          title = "Cloud SQL CPU"
          ts = {
            filter      = "metric.type=\"cloudsql.googleapis.com/database/cpu/utilization\" resource.type=\"cloudsql_database\""
            aligner     = "ALIGN_MEAN"
            reducer     = null
            groupBy     = []
            denominator = null
          }
        },
        {
          title = "Cloud SQL connections (20 usable)"
          ts = {
            filter      = "metric.type=\"cloudsql.googleapis.com/database/postgresql/num_backends\" resource.type=\"cloudsql_database\""
            aligner     = "ALIGN_MEAN"
            reducer     = "REDUCE_SUM"
            groupBy     = []
            denominator = null
          }
        },
        # Written the way the API returns it (zero positions and empty lists
        # left out, targetAxis set), so plans show no diff after an apply.
        ] : merge({ for k, v in { xPos = (i % 2) * 6, yPos = floor(i / 2) * 4 } : k => v if v != 0 }, {
          width  = 6
          height = 4
          widget = {
            title = w.title
            xyChart = {
              dataSets = [{
                plotType   = "LINE"
                targetAxis = "Y1"
                # Branches differ in shape, so each is encoded to a string first.
                timeSeriesQuery = jsondecode(w.ts.denominator == null ? jsonencode({
                  timeSeriesFilter = {
                    filter = w.ts.filter
                    aggregation = merge(
                      { alignmentPeriod = "60s", perSeriesAligner = w.ts.aligner },
                      jsondecode(w.ts.reducer == null ? "{}" : jsonencode(merge({ crossSeriesReducer = w.ts.reducer }, length(w.ts.groupBy) == 0 ? {} : { groupByFields = w.ts.groupBy }))),
                    )
                  }
                  }) : jsonencode({
                  timeSeriesFilterRatio = {
                    numerator   = { filter = w.ts.filter, aggregation = { alignmentPeriod = "60s", perSeriesAligner = w.ts.aligner, crossSeriesReducer = w.ts.reducer } }
                    denominator = { filter = w.ts.denominator, aggregation = { alignmentPeriod = "60s", perSeriesAligner = w.ts.aligner, crossSeriesReducer = w.ts.reducer } }
                  }
                }))
              }]
            }
          }
      })]
    }
  })
}
