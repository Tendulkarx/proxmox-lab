variable "lab_domain" {
  description = "Base domain of every app address (1Password homelab-shared, DOMAIN), for Split DNS"
  type        = string
  sensitive   = false
}

variable "pihole_servers" {
  description = "Both Pi-holes: primary on prdsrv2, second on prdsrv3"
  type        = list(string)
  default     = ["10.69.20.114", "10.69.20.115"]
}
