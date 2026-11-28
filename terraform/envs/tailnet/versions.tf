terraform {
  required_version = ">= 1.6"
  # State in Postgres on prdsrv2 (database terraform, schema tf_tailnet), like lab and prod (decision 90)
  backend "pg" {
    schema_name = "tf_tailnet"
  }
  required_providers {
    tailscale = {
      source  = "tailscale/tailscale"
      version = "~> 0.30"
    }
  }
}
