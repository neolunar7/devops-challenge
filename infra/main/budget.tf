# Budgets must use the billing account's currency, which is KRW.
# 90,000 KRW is roughly USD 60.
resource "google_billing_budget" "currencies" {
  billing_account = data.google_project.this.billing_account
  display_name    = "${var.project_id} monthly"

  budget_filter {
    projects = ["projects/${data.google_project.this.number}"]
  }

  amount {
    specified_amount {
      currency_code = "KRW"
      units         = "90000"
    }
  }

  threshold_rules {
    threshold_percent = 0.5
  }

  threshold_rules {
    threshold_percent = 0.9
  }

  threshold_rules {
    threshold_percent = 1.0
  }

  depends_on = [google_project_service.apis]
}
