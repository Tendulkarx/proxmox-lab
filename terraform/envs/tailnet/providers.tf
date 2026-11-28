# The tailnet itself: access rules, DNS. Remote access into VLAN 20 through the subnet router on
# prdsrv3 (homelab-apps `tailscale`; decision 91).
# OAuth client "proxmox-lab" from 1Password homelab-tailscale, through .env.op:
#   TAILSCALE_OAUTH_CLIENT_ID / TAILSCALE_OAUTH_CLIENT_SECRET (scopes: policy file, DNS, devices
#   core and routes, auth keys; tag:router). Tailnet "-" is the client's own.
provider "tailscale" {
  tailnet = "-"
}
