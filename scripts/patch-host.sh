#!/usr/bin/env bash
# OS updates on one Proxmox host (make patch-host NAME=prx2), safe to run away from home.
#
# The upgrade runs on the host as its own systemd unit, not inside this SSH session, so a
# dropped connection cannot stop it halfway (prx2 holds the Tailscale router in prdsrv3; a
# reboot there cuts the tunnel for two or three minutes). This script only starts it and
# waits, reconnecting as often as it needs to.
#
#   1. refuses during the night window (backups, dumps, off-site, drift checks) and while a
#      backup is running
#   2. shows the pending packages and asks before upgrading (nothing restarts yet)
#   3. apt full-upgrade in a transient unit; then dpkg --audit and what is left pending
#   4. if the host needs a reboot: asks, reboots, waits for the host and for every guest that
#      was running before (they come back in their start order)
#
# Order for the whole lab: docs/runbook.md, "Updating everything".
set -euo pipefail
KEY=~/.ssh/id_ed25519_homelab
case ${1:-} in
  prx1) ip=10.69.20.130 ;;
  prx2) ip=10.69.20.131 ;;
  *) echo "Usage: make patch-host NAME=prx1|prx2" >&2; exit 2 ;;
esac
name=$1
r() { ssh -i "$KEY" -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=5 "root@$ip" "$@"; }
ask() { local a; read -r -p "$1 Type yes: " a; [ "$a" = yes ]; }
# shellcheck disable=SC2016  # the $ fields are for awk on the host
guests() { r 'qm list | awk "NR > 1 && \$3 == \"running\" {print \$1}"; pct list | awk "NR > 1 && \$2 == \"running\" {print \$1}"' | sort; }

# 1. Not while the night jobs run (01:30 dumps to 04:50 drift checks), nor during a backup
hhmm=$(r 'date +%H%M')
if [ "$hhmm" -ge 0115 ] && [ "$hhmm" -le 0500 ] && [ "${FORCE:-}" != 1 ]; then
  echo "$name: it is $hhmm there, inside the 01:15 to 05:00 backup window. FORCE=1 to go anyway." >&2; exit 1
fi
if r 'pgrep -f "^task UPID:[^ ]*:vzdump:" >/dev/null'; then
  echo "$name: a backup is running; try again when it has finished." >&2; exit 1
fi

# 2. What is waiting
r 'apt-get update -qq'
pending=$(r 'apt-get -s dist-upgrade | grep "^Inst"' || true)
count=$(grep -c . <<<"$pending" || true)
if [ "$count" -eq 0 ]; then
  echo "$name: no updates waiting."
else
  echo "$name: $count packages to upgrade. The ones that matter:"
  grep -E "^Inst (proxmox-ve|pve-manager|proxmox-backup-server|proxmox-kernel|pve-qemu-kvm|lxc-pve|zfsutils)" <<<"$pending" \
    | awk '{print "   ", $2, $3, "->", $4}' | tr -d '[](' || echo "    (no Proxmox, kernel or QEMU packages)"
  ask "Upgrade $name now? Guests keep running; nothing restarts until the reboot question." || { echo "Nothing changed."; exit 0; }

  # 3. Upgrade in its own unit; its exit code lands in /run/patch-host.rc
  unit="patch-host-$(date +%Y%m%d%H%M)"
  r "rm -f /run/patch-host.rc; systemd-run --quiet --unit=$unit --collect --setenv=DEBIAN_FRONTEND=noninteractive \
     sh -c 'apt-get -y -o Dpkg::Options::=--force-confold full-upgrade; echo \$? > /run/patch-host.rc'"
  echo "Upgrading (unit $unit on $name; it carries on if this connection drops) ..."
  for _ in $(seq 1 180); do
    rc=$(r 'cat /run/patch-host.rc 2>/dev/null' 2>/dev/null || true)
    [ -n "$rc" ] && break
    sleep 10
  done
  [ -n "${rc:-}" ] || { echo "Still running after 30 minutes: ssh $name, journalctl -u $unit -f" >&2; exit 1; }
  r "journalctl -u $unit -o cat | tail -4" | sed 's/^/   /'
  [ "$rc" = 0 ] || { echo "$name: apt failed (exit $rc). Read: ssh $name journalctl -u $unit" >&2; exit 1; }
  r 'dpkg --audit' | sed 's/^/   dpkg: /'
  echo "$name: upgraded; $(r 'apt-get -s dist-upgrade | grep -c "^Inst"' || true) packages still pending."
fi

# 4. Reboot only if the host asks for one, and only when you say so
if ! r 'test -f /var/run/reboot-required'; then
  echo "$name: no reboot needed. Running kernel $(r 'uname -r')."
  exit 0
fi
before=$(guests)
msg="Reboot $name now? Its guests ($(tr '\n' ' ' <<<"$before")) stop and start again; expect 3 to 5 minutes."
[ "$name" = prx2 ] && msg="$msg Tailscale (prdsrv3) and the Backup Server are down meanwhile."
ask "$msg" || { echo "Not rebooted. Later: make patch-host NAME=$name (only the reboot is left)."; exit 0; }
r 'nohup sh -c "sleep 2; systemctl reboot" >/dev/null 2>&1 &'
echo "Rebooting $name ..."
sleep 60
for _ in $(seq 1 90); do r true 2>/dev/null && break; sleep 10; done
r true 2>/dev/null || { echo "$name is not back after 16 minutes. From home: Proxmox console, or the host itself." >&2; exit 1; }
echo "$name is back on kernel $(r 'uname -r'). Waiting for its guests ..."
for _ in $(seq 1 60); do
  missing=$(comm -23 <(echo "$before") <(guests 2>/dev/null || true))
  [ -z "$missing" ] && break
  sleep 10
done
if [ -n "$missing" ]; then
  echo "Not running after 10 minutes: $(tr '\n' ' ' <<<"$missing")(check with make status)" >&2; exit 1
fi
echo "Done: every guest that was running is running again. Containers inside them: make patch ENV=prod NAME=<guest> reports them."
