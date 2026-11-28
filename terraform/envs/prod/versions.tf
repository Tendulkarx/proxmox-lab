terraform {
  required_version = ">= 1.6"
  # State in Postgres on prdsrv2 (database terraform, schema tf_prod), shared by the Mac and
  # Semaphore, with locking. The connection string is PG_CONN_STR, from 1Password through .env.op
  # (item proxmox-terraform-state). Decision 90.
  backend "pg" {
    schema_name = "tf_prod"
  }
  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.114"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}
