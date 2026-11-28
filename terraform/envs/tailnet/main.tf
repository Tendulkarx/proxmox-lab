# The whole access-control file. Edit policy.hujson here, not in the admin console: a change made
# there is overwritten by the next `make up ENV=tailnet` (and `make plan ENV=tailnet` shows it).
resource "tailscale_acl" "policy" {
  acl                        = file("${path.module}/policy.hujson")
  overwrite_existing_content = true
}

# Split DNS: only lookups for the lab's domain go to the Pi-holes (through the subnet router), so
# app addresses resolve to Caddy away from home; every other lookup uses the device's own DNS.
resource "tailscale_dns_split_nameservers" "lab" {
  domain      = var.lab_domain
  nameservers = var.pihole_servers
}

# MagicDNS (device names on the tailnet) stays on, as Tailscale sets it up.
resource "tailscale_dns_preferences" "this" {
  magic_dns = true
}
