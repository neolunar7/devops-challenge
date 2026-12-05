# Budgets must use the billing account's currency, which is KRW.
# 180,000 KRW is roughly USD 125, just above the ~USD 122/month estimate
# in the README, so the 100% alert means spend went past the plan.
resource "google_billing_budget" "currencies" {
  billing_account = data.google_project.this.billing_account
  display_name    = "${var.project_id} monthly"

  budget_filter {
    projects = ["projects/${data.google_project.this.number}"]
    # Count spend before credits. With credits included, free-trial credit
    # nets usage to ~0 and the alert never fires.
    credit_types_treatment = "EXCLUDE_ALL_CREDITS"
  }

  amount {
    specified_amount {
      currency_code = "KRW"
      units         = "180000"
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
