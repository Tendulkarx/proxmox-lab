# Runbook

How O'Neil works with this repo day to day, with or without Claude.

## One-off setup on the Mac

| What | How |
|---|---|
| Tools | `brew install hashicorp/tap/terraform 1password-cli ansible` |
| 1Password CLI | 1Password app: Settings, Developer, "Integrate with 1Password CLI" |
| SSH key in keychain | `ssh-add --apple-use-keychain ~/.ssh/id_ed25519_homelab` |
| Ansible collections | `make ansible-deps` |
| Terraform providers | `make init` and `make init ENV=prod` |
| Sanity check | `make check` |
| Claude Code | `npm install -g @anthropic-ai/claude-code` (or the installer), then `cd ~/development/proxmox-lab && claude` |

## Asking Claude to do things

Run Claude Code **from this folder** (in Warp, Orca or any terminal). It reads `CLAUDE.md`
automatically and runs commands on your Mac, which is the machine that can reach the lab.

- Read-only commands (`make plan`, `make audit`, `git diff`) run without asking.
- Anything that changes the lab (`make up`, `make configure`, `make patch`) asks you first.
- Touch ID prompts from 1Password are expected whenever Terraform runs.

Shortcuts (type in Claude Code):

| Command | Does |
|---|---|
| `/audit` | full read-only health check, prioritised findings, updates the review doc |
| `/new-vm web1 4 4096 40` | creates and configures a lab VM |
| `/patch prdsrv2` | backup, OS updates, supervised reboot, containers checked |

Or just ask in plain English: "resize prdsrv2 to 6 cores", "why is Pi-hole slow?",
"destroy all lab VMs".

## Commands (without Claude)

From any folder, `lab <command>` runs the make target here (`lab` alone goes to the repo);
`cheat` lists every custom command. `make help` is the full list. The ones you will use most:

| Task | Command |
|---|---|
| How is everything? | `lab status`: hosts, VMs, pending hardware changes, backup disk, last nightly backup |
| Backup a VM now | `lab backup prdsrv1` |
| Apply pending hardware changes | `lab restart prdsrv1` (full stop and start; asks first) |
| New lab VM | add a line to `terraform/envs/lab/vms.auto.tfvars`, then `make up` and `make configure` |
| Remove lab VM | delete its line and `make up`, or `make down NAME=<vm>` |
| Log in | `make ssh NAME=<vm>` |
| Health check | `make audit` (reports in `audit/`) |
| Did the lab drift from the repo? | Semaphore checks every night (`semaphore.`): an email or `Drift checks (Semaphore)` down means a check found a difference; the run's last line says which. Run one now: Semaphore, project proxmox-lab, the job, **Run**. On the Mac without Semaphore: `make plan ENV=prod`, `make hosts-check`, `make configure ENV=prod ARGS="--check --diff"` |
| Reach the lab away from home | Tailscale on the device (On Demand), then the usual names; rules and DNS: `make plan ENV=tailnet` / `make up ENV=tailnet` (`terraform/envs/tailnet/policy.hujson`); fallback: Teleport |
| Preview prod changes | `make plan ENV=prod` |
| Apply prod changes | `make up ENV=prod` |
| Re-apply VM config | `make configure ENV=prod` / `ENV=lab` |
| Host hardening | `make hosts-check`, then `make hosts` |
| Patch a VM | `make patch ENV=prod NAME=prdsrv2` |
| Patch a Proxmox host | `make patch-host NAME=prx2` (asks before upgrading and before rebooting) |
| Update everything | the next section |

## Updating everything

From the bottom up: the Backup Server first, then each host, then its guests, and the apps
last. Each layer then changes on one already checked, and a fault points at one change
(decision 92). Keep clear of 01:15 to 05:00 (dumps, backups, off-site, drift checks).
Every exact command, at home and away, step by step: vault
`30-resources/homelab/Guide - Updating the Home Lab.md`.

1. `lab status`: every guest running, last night's backups OK. Read
   `cd ~/development/homelab-apps && ./check-updates.sh`; leave major versions (Postgres in
   particular) for a session of their own.
2. **prx2**: `make backup NAME=prdsrv3`, then `make patch-host NAME=prx2` (the Backup Server and
   kernel; the reboot brings prdsrv3 back). Then `make patch ENV=prod NAME=prdsrv3`.
   Check the Backup Server page (port 8007) and that both Pi-holes answer.
3. **prx1**: `make backup NAME=prdsrv2 STORAGE=pbs`, `make backup NAME=prdsrv1 STORAGE=pbs`
   (without `STORAGE=pbs` they land on prx1's own `data`), then `make patch-host NAME=prx1`
   (the start order brings prdsrv2 up before prdsrv1).
4. **Guests on prx1**: `make patch ENV=prod NAME=prdsrv2`, then `prdsrv1` (its apps need
   prdsrv2's databases; prdsrv3's Pi-hole answers DNS meanwhile).
5. **Apps**: `./update.sh --dry-run`, read the notes for n8n, Metabase, Paperless and the
   databases, then `./update.sh` without `tailscale` when away (see below).
6. **Check**: `lab status`, Uptime Kuma all green, run the Semaphore drift job now. A browser
   that cannot reach the apps afterwards is holding dead connections: quit it fully and reopen.

**Away from home (over Tailscale)** the tunnel runs through prdsrv3 on prx2, so three steps cut
it for a minute or three: the prx2 reboot, patching prdsrv3 (the Docker update restarts every
container on it) and updating the `tailscale` app. A step interrupted halfway can leave apt
half-installed, or the router stopped with no way back in. So:

- prx2: `make patch-host` is already safe; the upgrade runs on the host, and the script
  reconnects after the reboot.
- prdsrv3: start the upgrade on the container itself, wait for its exit code, then let
  `make patch` confirm it:
  `ssh prdsrv3 'sudo rm -f /run/patch.rc; sudo systemd-run --unit=patch --collect --setenv=DEBIAN_FRONTEND=noninteractive sh -c "apt-get update -qq && apt-get -y -o Dpkg::Options::=--force-confold full-upgrade; echo \$? > /run/patch.rc"'`,
  then `until ssh -o ConnectTimeout=5 prdsrv3 'cat /run/patch.rc' 2>/dev/null; do sleep 15; done`
  (prints `0` when done), then `make patch ENV=prod NAME=prdsrv3` (expect "packages changed: False").
- `tailscale`, last: bump its tag in homelab-apps, commit and push, then
  `ssh prdsrv3 'cd /opt/docker && git pull -q && cd tailscale && docker compose pull -q && sudo systemd-run --unit=ts-update --collect --property=WorkingDirectory=/opt/docker/tailscale sh -c "sleep 3; docker compose up -d"'`
  (the new image downloads before the tunnel drops; prdsrv3 restarts it alone). Remove the
  old image afterwards.

## When something goes wrong

- `REMOTE HOST IDENTIFICATION HAS CHANGED` for a lab VM: `make forget-host NAME=<vm>`.
- `Missing sudo password` on a new hand-built VM: run `make configure ... ARGS="-K"` once.
- Terraform `403 Permission check failed (/, Sys.Modify)`: that setting is host-level; it
  belongs in `ansible/roles/pve_host` (see decision 11 and the start-order change).
- A prod VM restart is always your call: `lab restart <vm>` (it asks first). A restart from
  inside the guest does **not** apply hardware changes; `lab status` shows any still pending.
- The backup disk filling up, or backups growing: `docs/reclaim-disk-space.md`.
- Every alert arrives under the Gmail label `Homelab` (sent to `<user>+homelab@gmail.com`).
- A backup alert email (Proxmox, Backup Server) or a down "Database dumps" / "App backups" /
  "Off-site copy" monitor: `journalctl -u db-dumps -u db-offsite` on that host; re-run with
  `sudo systemctl start db-dumps db-offsite`. Restores: `docs/disaster-recovery.md`.
- An app needs `docker compose up` on a host: only its own folders are there (homelab-apps
  `hosts/<host>`). A new app: add its folder to the right list first.
- Ports published by Docker bypass UFW; UFW (role `firewall`) only guards SSH on the VMs.
- Setting up any Windows or Mac machine: the dotfiles README and its troubleshooting section.
  The old Windows prdsrv1 is only a backup now (`archive` on prx2, lab-rebuild-plan phase 5).
