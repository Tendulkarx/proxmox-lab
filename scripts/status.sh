#!/usr/bin/env bash
# One-screen health check of both Proxmox hosts (make status). Read-only.
# For each host: uptime, every VM and container with its state and any pending hardware
# change, the `data` disk (VM disks and backups share it), and the last nightly backup job.
set -uo pipefail
KEY=~/.ssh/id_ed25519_homelab

for h in prx1:10.69.20.130 prx2:10.69.20.131; do
  name=${h%%:*}; ip=${h#*:}
  echo "== $name ($ip)"
  ssh -i "$KEY" -o BatchMode=yes -o ConnectTimeout=5 "root@$ip" 'bash -s' <<'EOF' 2>/dev/null || echo "   not reachable"
up=$(uptime -p | sed "s/^up //")
echo "   up $up; RAM free $(free -g | awk "/^Mem/ {print \$7}") GB of $(free -g | awk "/^Mem/ {print \$2}")"
# VMs (qm) and containers (pct) together, by VMID. pct's Lock column is often empty, so its
# name is the last field
{ qm list 2>/dev/null | awk 'NR > 1 {print "qm", $1, $2, $3}'
  pct list 2>/dev/null | awk 'NR > 1 {print "pct", $1, $NF, $2}'; } | sort -k2,2n |
while read -r cmd id vm state; do
  pending=$($cmd pending "$id" 2>/dev/null | grep -c "^new")
  note=""; [ "$cmd" = pct ] && note="  (container)"
  [ "$pending" -gt 0 ] && note="$note  (hardware change pending: needs a full stop and start)"
  printf "   %-5s %-22s %s%s\n" "$id" "$vm" "$state" "$note"
done
if [ -d /mnt/pve/data ]; then
  df -h /mnt/pve/data | awk 'NR == 2 {printf "   data disk: %s used of %s (%s), %s free\n", $3, $2, $5, $4}'
fi
# The scheduled job is the newest vzdump task whose log starts with `--quiet 1`: the scheduler
# always adds it, one-off backups never do. (The task ID can't tell them apart: a job that
# covers one guest, like prx2's, names that guest just as a one-off backup does.) Recent tasks
# sit in `active` until they are rotated into `index`.
last=""
for upid in $(cat /var/log/pve/tasks/index /var/log/pve/tasks/active 2>/dev/null |
              awk '$1 ~ /:vzdump:/ {print $1}' | sort -u -t: -k5,5 | tail -20 | tac); do
  head -1 /var/log/pve/tasks/*/"$upid" 2>/dev/null | grep -q -- "--quiet 1" && { last=$upid; break; }
done
if [ -n "$last" ]; then
  when=$(date -d "@$((16#$(echo "$last" | cut -d: -f5)))" "+%a %d %b %H:%M" 2>/dev/null)
  result=$(pvenode task status "$last" --output-format json 2>/dev/null | sed -n 's/.*"exitstatus":"\([^"]*\)".*/\1/p')
  echo "   last nightly backup: $when, result: ${result:-still running}"
else
  echo "   last nightly backup: none in the recent task log"
fi
EOF
done
