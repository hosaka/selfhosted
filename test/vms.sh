#!/bin/bash
# shellcheck disable=SC2154 # out, the test environment's directory, comes with the line that sources this
#
# Sourced by the test recipes after `{{ logger }}`, `{{ vms }}`. Points incus at the test project on the workstation's
# own daemon, never a remote or the workstation's client config.

export INCUS_CONF=$out/incus INCUS_PROJECT=selfhosted-test

vm_status() { incus list local: -f csv -c n,s | awk -F, -v vm="$1" '$1 == vm { print $2 }'; }
running_vms() { incus list local: -f csv -c n,s | awk -F, '$2 == "RUNNING" { print "local:" $1 }'; }

# all members from the same moment, the cluster database, OVN's raft and LINSTOR expect that
stop_vms() {
  local running stuck
  mapfile -t running < <(running_vms)
  if [ ${#running[@]} -gt 0 ] && ! incus stop "${running[@]}" --timeout 300; then
    # stop refuses a stopped VM, and the VMs that did stop in time are
    mapfile -t stuck < <(running_vms)
    if [ ${#stuck[@]} -gt 0 ]; then incus stop "${stuck[@]}" --force; fi
  fi
}

# the VMs' extra disks, instance snapshots leave attached volumes out
disks() { incus storage volume list local:selfhosted-test type=custom -f csv -c n; }

has_snapshot() { grep -qxF -- "$2" < <(incus snapshot list "local:$1" -f csv -c n); }

# the disks and the VMs installed in the snapshot named $1 that lack it, with $2 the snapshot's installed directory,
# replacing a VM deletes its snapshots, and a VM that wasn't installed is a lost node, which may have been rebuilt since
missing_snapshot() {
  local vm volume
  while IFS= read -r vm; do
    if [ -e "$2/$vm" ] && ! has_snapshot "$vm" "$1"; then echo "$vm"; fi
  done < <(incus list local: -f csv -c n)
  while IFS= read -r volume; do
    if ! grep -qxF -- "$1" < <(incus storage volume snapshot list local:selfhosted-test "$volume" -f csv -c n); then
      echo "$volume"
    fi
  done < <(disks)
}

# the agent comes up within a minute of a boot, unless IncusOS didn't start
wait_agent() {
  if incus wait "local:$1" agent --timeout 300; then return 0; fi
  local console
  console=$(incus console "local:$1" --show-log 2>&1 | tr -d '\r' | tail -40)
  if grep -qF 'Unable to determine SecureBoot state' <<<"$console"; then
    error "$1: its firmware has no Secure Boot, set TEST_SECUREBOOT=true and install it again"
  fi
  printf '%s\n' "$console" >&2
  error "$1: no agent after 5 minutes"
}

# waits up to 20 minutes for a line in the incus-osd journal of a VM's current boot
wait_log() {
  local vm=$1 line=$2 deadline=$((SECONDS + 1200))
  # -n keeps exec off stdin, which would swallow the rest of a loop's input that calls this
  until grep -qF -- "$line" < <(incus exec "local:$vm" -n -- journalctl -b -u incus-osd -o cat 2>/dev/null); do
    if [ "$(vm_status "$vm")" != RUNNING ]; then error "$vm stopped waiting for: $line"; fi
    if [ "$SECONDS" -ge "$deadline" ]; then
      incus exec "local:$vm" -n -- journalctl -b -u incus-osd -n 20 --no-pager >&2 || true
      error "$vm: no \"$line\" in its journal after 20 minutes"
    fi
    sleep 5
  done
}
