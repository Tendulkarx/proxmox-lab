#!/usr/bin/env bash
# Nightly drift check: does the lab still match this repo? Run by Semaphore on prdsrv1 (decision 89);
# changes nothing. Exit 0 = matches, 2 = something differs (Semaphore marks the run failed and
# emails), 1 = the check itself failed.
#   scripts/drift-check.sh terraform   terraform plan for prod (read-only Proxmox token)
#   scripts/drift-check.sh hosts       Ansible --check --diff against prx1 and prx2 (make hosts-check)
#   scripts/drift-check.sh vms         Ansible --check --diff against the prod VMs (make configure ENV=prod)
# Environment (Semaphore's secrets). terraform: PG_CONN_STR, TF_VAR_prx1_api_token,
# TF_VAR_prx2_api_token, SSH_PUBLIC_KEY (the VMs' cloud-init key). Ansible: SSH_PRIVATE_KEY_B64,
# DOMAIN, PVE_ALERT_USER, PVE_ALERT_PASSWORD, BESZEL_AGENT_TOKEN, BESZEL_AGENT_KEY,
# VM_CONSOLE_PASSWORD (each role reads $NAME before 1Password). Both: KUMA_PUSH_URL (optional).
# On the Mac the make targets do the same with 1Password; this script is for a machine without it.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

# Prints the result and, if KUMA_PUSH_URL is set, reports it to Uptime Kuma (push monitor "Drift checks
# (Semaphore)", Backups and jobs): up when it matches, down with the reason otherwise. A missed night
# shows there as no heartbeat.
summary() {
  echo; echo "== drift-check $1: $2"
  [ -n "${KUMA_PUSH_URL:-}" ] || return 0
  local status=down; case $2 in "matches the repo") status=up ;; esac
  curl -fsS -o /dev/null --max-time 15 -G "$KUMA_PUSH_URL" --data-urlencode "status=$status" \
    --data-urlencode "msg=$1: $2" || echo "(heartbeat to Uptime Kuma failed)"
}

ansible_check() {  # <inventory> <playbook> [extra args]: exit 2 if any task would change
  local inv=$1 play=$2 key log; shift 2
  key=$(mktemp) log=$(mktemp)
  trap 'rm -f "$key" "$log"' RETURN
  printf '%s' "$SSH_PRIVATE_KEY_B64" | base64 -d > "$key" && chmod 600 "$key" || return 1
  (cd ansible && ANSIBLE_CONFIG="$PWD/ansible.cfg" ANSIBLE_FORCE_COLOR=0 \
    ansible-playbook -i "$inv" "$play" --check --diff --private-key "$key" "$@") | tee "$log"
  local rc=${PIPESTATUS[0]}
  # PLAY RECAP lines: "<host> : ok=N changed=N unreachable=N failed=N ..."
  local changed bad
  changed=$(grep -E '^\S+\s+:\s+ok=' "$log" | grep -vE 'changed=0 ' | awk '{print $1}' | paste -sd ' ' -)
  bad=$(grep -E '^\S+\s+:\s+ok=' "$log" | grep -E 'unreachable=[1-9]|failed=[1-9]' | awk '{print $1}' | paste -sd ' ' -)
  if [ -n "$bad" ] || { [ "$rc" -ne 0 ] && [ -z "$changed" ]; }; then
    summary "$MODE" "ERROR (unreachable or failed: ${bad:-see above})"; return 1
  fi
  if [ -n "$changed" ]; then
    summary "$MODE" "DRIFT on $changed: the lines marked changed above differ from the repo"; return 2
  fi
  summary "$MODE" "matches the repo"; return 0
}

MODE=${1:-}
case $MODE in
  terraform)
    cd terraform/envs/prod || exit 1
    export TF_IN_AUTOMATION=1 TF_PLUGIN_CACHE_DIR=${TF_PLUGIN_CACHE_DIR:-$HOME/.terraform.d/plugin-cache}
    mkdir -p "$TF_PLUGIN_CACHE_DIR"
    # The VMs' cloud-init key is read from a file (~/.ssh on the Mac); here it comes from SSH_PUBLIC_KEY
    if [ -n "${SSH_PUBLIC_KEY:-}" ]; then
      pub=$(mktemp); printf '%s\n' "$SSH_PUBLIC_KEY" > "$pub"; export TF_VAR_ssh_public_key_file=$pub
    fi
    terraform init -input=false -no-color > /dev/null || { summary terraform "ERROR (init)"; exit 1; }
    terraform plan -input=false -no-color -lock-timeout=120s -detailed-exitcode -out=drift.tfplan
    rc=$?
    [ $rc -eq 0 ] && { summary terraform "matches the repo"; exit 0; }
    [ $rc -eq 2 ] || { summary terraform "ERROR (plan)"; exit 1; }
    # The ssh config file Terraform writes on the Mac (local_file) is never in this checkout: ignore it
    real=$(terraform show -json drift.tfplan | jq -r '.resource_changes[]
      | select(.type != "local_file" and (.change.actions | index("no-op") | not)) | .address')
    rm -f drift.tfplan
    if [ -n "$real" ]; then summary terraform "DRIFT: $(echo $real)"; exit 2; fi
    summary terraform "matches the repo"; exit 0 ;;
  hosts) ansible_check inventory/proxmox.yml playbooks/proxmox-hosts.yml; exit $? ;;
  # The shell role is skipped: it copies O'Neil's dotfiles from the Mac, and a prompt is not infrastructure
  vms)   ansible_check inventory/prod.yml playbooks/site.yml --skip-tags shell; exit $? ;;
  *) sed -n '2,11p' "$0"; exit 1 ;;
esac
