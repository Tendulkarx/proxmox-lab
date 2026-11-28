# Expanding proxmox-lab

Recipes for growing the lab, from the everyday to the ambitious. Each one keeps the same
rule: the change lives in the repo first, then `make` applies it. With Claude Code you can
simply ask for any of these; the recipe is what it will follow.

## Everyday

### A lab VM

Add one line to `terraform/envs/lab/vms.auto.tfvars`, then `make up` and `make configure`.
Lab VMs are named `tstsrv<N>` using the lowest free number, with VMID 899 + N (tstsrv1 is
900 at .200, tstsrv3 is 902 at .202); `make plan` rejects any other name:

```hcl
tstsrv3 = { vmid = 902, cores = 4, memory_mb = 4096, disk_gb = 40, tags = ["docker"] }
```

Or in Claude Code: `/new-vm 4 4096 40`. Remove it by deleting the line and `make up`.
Once it exists, `ssh tstsrv<N>` works from the Mac (see decision 44).

### Change a prod VM's hardware

Edit its block in `terraform/envs/prod/prod.tf` (cores, memory, disk size, tags), then
`make plan ENV=prod` and `make up ENV=prod`. CPU type, cores beyond hot-plug and most disk
flags wait for you to stop and start the VM. Disk size can only grow.

### Change something inside every VM

Edit the relevant role (`vm_baseline` for system settings, `shell` for the prompt and tools,
`docker` for Docker), then `make configure ENV=lab` first, check it, then `ENV=prod`.
Preview prod with `ARGS="--check --diff"`.

### Change something on the hosts

Edit `ansible/roles/pve_host` (defaults for values, tasks for new behaviour), then
`make hosts-check` and `make hosts`. Use `--tags <tag>` to run one part only.

## New permanent (prod) VM

Built from the template, so it is fully reproducible from code. The `prod-vm` module adds
`prevent_destroy` and `reboot_after_update = false`.

1. Pick the name, VMID and IP (the rules are at the top of `terraform/envs/prod/vms.auto.tfvars`):
   - name `prdsrv<N>`, lowest free N; VMID 99 + N (prdsrv3 = 102)
   - IP: the highest IP any prod VM uses, plus one (today .114, so prdsrv3 = .115). Check from
     prx1 that it is free: `ping -c1 <ip>; ip neigh show <ip>` shows INCOMPLETE or FAILED.
   `make plan ENV=prod` rejects a wrong name, a clashing IP or the lab range.
2. Add one line to `terraform/envs/prod/vms.auto.tfvars`:
   `prdsrv3 = { vmid = 102, ip = "10.69.20.115", cores = 4, memory_mb = 8192, disk_gb = 60 }`
3. `make plan ENV=prod` (expect 1 to add), then `make up ENV=prod`.
4. Add it to `ansible/inventory/prod.yml`, then `make configure ENV=prod NAME=<vm>`.
   `ssh <vm>` works from the Mac straight after step 3.
5. Start order: add its VMID to `pve_startup` in `ansible/roles/pve_host/defaults/main.yml`,
   then `make hosts-check` and `make hosts`. The nightly backup picks it up automatically
   (only the lab VMIDs are excluded).
6. Add a UniFi DNS record if it needs a name.

## New production app (prdsrv1)

Look before building: read the homelab-apps README, pick a name and check it, its port and the
`<name>.` address are free, and read the app's own docs for its API. Then do every step below; an
app is not finished until the last one is done. Steps that change a Proxmox host need O'Neil's
go-ahead after a preview (house rules).

1. **homelab-apps**: a folder `<app>/` with `docker-compose.yml` (exact image tag, never `latest`;
   `container_name`; the external `proxy` network for whatever Caddy reaches; `${DOMAIN:?}` for the
   address; data in `./data`; any published port on `127.0.0.1` only) and `.env.example` holding
   only `op://` references. Add the folder to `hosts/prdsrv1`, a route to `caddy/etc/Caddyfile`,
   and a row to the README table.
2. **1Password**: one item per app, `homelab-<app>` in vault Development (never a second item for
   the web sign-in). A Login item when the app has a web sign-in (username `turbx`, a generated
   password, website the full `https://<app>.<domain>` address, so autofill works), otherwise a
   Secure Note (Caddy, the databases). One field per `.env` line in section `env`; tags `Homelab/app-env`,
   `Homelab/prdsrv1` and a role tag (`Homelab/monitoring`, `Homelab/network`, ...); the notes line
   "Environment for /opt/docker/<app>/.env on prdsrv1 (10.69.20.113) ... Reference:
   op://Development/homelab-<app>/env/<NAME>". Shared values (`DOMAIN`, a key another app owns)
   are referenced from their own item, never copied.
3. **Deploy**: commit and push; on prdsrv1 `git pull`, `git sparse-checkout set $(cat
   hosts/$(hostname -s))`; write `.env` with `op inject -i .env.example` piped over SSH (mode 600);
   `docker compose up -d`; reload Caddy. Verify the HTTPS address, the 1Password login, and that
   any default login is refused.
4. **Backups**: if the app keeps state beyond files Proxmox backs up consistently (a database,
   SQLite), add a part to `backups/dump.sh` (online copy) and its line in the header; the off-site
   copy takes all of `/opt/backups`. Test the part once.
5. **Monitoring and dashboard**: any email the app sends about the lab (alerts, failed jobs,
   certificate notices) goes to `ALERT_EMAIL` in `homelab-shared` (the `+homelab` address, which
   Gmail labels Homelab), referenced, never typed in. An Uptime Kuma HTTP monitor (60 s, the Gmail notification, the
   app's health address) placed in the `Apps` group of status page `homelab`; a tile in
   `homarr/apps.toml` (and `build-board.py`), then `python3 homarr/theme/layout.py --dry-run` and
   the real run; the host line in `homarr/widgets/notes.html`. Check `./check-updates.sh` lists the
   image. Dozzle, Beszel and Arcane pick the containers up by themselves: confirm.
6. **API and first visit**: find the app's API, create read-only integrations it can use (a
   Proxmox user `<app>@pve` with role `PVEAuditor` and a token per host; existing keys referenced
   from 1Password), and configure the app through the API so the first visit is not empty.
   Then add it to the Homelable map, which cannot see Docker by itself: a node of type Docker
   Container under its server (no IP: Homelable refuses a second node with the server's address),
   linked to the server with a `virtual` link, its role in the notes, and a check on the same
   address as its Uptime Kuma monitor (`https` for a web app, `tcp` `<ip>:<port>` for a database).
   Helpers (a broker, a socket proxy, an agent) stay off the map. Fill in its Homelable page
   (Documentation; a node added through the API gets no page, so make it with
   `POST /api/v1/documents/scaffold` and the node's `device_id`): the one-line summary, Configuration (homelab-apps
   folder, 1Password item), Operations (restart, backup, update, monitor), Troubleshooting,
   Dependencies and criticality (`high` if other things break without it). Only those sections:
   the rest is regenerated from the device. Short facts there, longer guides in the vault, linked.
   If it changes what depends on what, update the Library page **What depends on what**.
7. **Documentation**: the prdsrv1 rows in `docs/home-setup-map.md` (and the dumps line, if step 4
   applied), `docs/disaster-recovery.md` likewise, a row in `docs/decisions.md`; in the vault,
   `Reference - Home Network` (host rows and service table), `Reference - Self-Hosted Services`,
   `Guide - Home Lab Secret Rotation`, and a guide note for the app linked from `Index - Home Lab`;
   a row in agentic-os `07-home-tech/MEMORY.md`.

proxmox-lab and homelab-apps are public: no domain, Gmail address, secret or hash in either.

## Deploying applications from the repo (the next big step)

Today prdsrv2's Docker stacks are edited by hand in `/opt/docker`. Bringing them into the repo
makes them rebuildable (see `docs/disaster-recovery.md`, gap G2):

1. Copy each `/opt/docker/<stack>/docker-compose.yml` (and non-secret config such as the
   Caddyfile) into `stacks/<stack>/` in this repo. Secrets stay out: each stack's `.env`
   becomes an `.env.op` of `op://` references, or an Ansible-vault file.
2. Add an Ansible role `stacks` that, per host, copies the stack files, renders `.env` from
   1Password, runs `docker compose up -d`, and keeps a list of which stacks belong to which VM
   in `inventory/host_vars/<vm>.yml`.
3. Pin every image to a version (no `:latest`), so a redeploy gives the same result.
4. From then on: edit in the repo, `make configure ENV=prod`, and the VM follows.

## New Proxmox host

1. Install PVE 9, set its static IP on `vmbr0`, create and mount its `data` disk (see
   `docs/disaster-recovery.md`, "Rebuild a host").
2. Run `scripts/prep-host.sh` on it; save the token in 1Password as `proxmox-prx3-terraform`.
3. Add it to `.env.op`, a provider alias in each `terraform/envs/*/providers.tf`, a module
   block in `envs/lab/main.tf`, and `ansible/inventory/proxmox.yml`.
4. `make hosts`.

Clustering (one UI, live migration, shared config) is possible later, but needs unique
VMIDs across hosts (prdsrv1 and the old prdsrv3 both used 100) and ideally 3 nodes or a
QDevice for quorum. Keep standalone until there is a reason.

## Other directions

| Idea | How it fits |
|---|---|
| Proxmox Backup Server | A VM on prx2 (1 TB disk); both hosts' backup jobs point at it. Top priority, see DR |
| LXC containers | bpg's `proxmox_virtual_environment_container` resource; lighter than VMs for single services. Christian Lempa's `proxmox-lxc` template is the model |
| Packer golden image | Christian's `proxmox-iso-ubuntu`: builds template 9000 from the ISO with everything pre-baked, replacing `prep-host.sh`'s template step |
| Other OSes | Another template (e.g. Debian 13 as 9001) and a `template_id` per VM |
| Windows in Ansible | WinRM or OpenSSH on prdsrv1, a `windows` inventory group, `ansible.windows` modules |
| Semaphore UI | **Running since 2026-11-28** (decision 89) for nightly drift checks only. Scheduled applies would be the next step; for now applying stays on the Mac |
| Monitoring | Uptime Kuma already runs; add node-exporter via Ansible and Grafana/Prometheus as a stack |
| Remote repo + CI | Push to a private GitHub repo; a CI job can run `terraform validate` and `ansible-lint` on every change |

## House rules when expanding

- One source of truth: if a setting exists in code, change it in code, never in the UI.
- Preview before apply, backup before risky changes, verify after.
- Record every non-obvious choice in `docs/decisions.md`.
- Keep secrets in 1Password; the repo stores references only.
