#!/bin/bash
# shellcheck disable=SC2154 # out and harness_cmd come with the lines that source this
#
# Sourced by the scenario recipes, `{{ scenario }}`, after `{{ logger }}`. A scenario reads as the runbook it rehearses:
# steps, the commands maintenance.md gives, and checks, each a sentence that passes or stops the scenario.

# shellcheck source=test/env.sh
. "$(dirname "${BASH_SOURCE[0]}")/env.sh"

# unattended, incus create, launch and storage volume create read their config from a stdin that isn't a terminal
# until it ends
exec </dev/null
# a failure inside $(...) stops the scenario too, not only the substitution
shopt -s inherit_errexit

probe_image=images:alpine/3.25
probe_marker='written before anything happened to the cluster'

# a test recipe, `harness restore bootstrapped` runs `just test restore bootstrapped`
harness() { "${harness_cmd[@]}" "$@"; }

step() { header "$*"; }

# the command's output only shows when the check fails
check() {
  local sentence=$1 output
  shift
  if ! output=$("$@" 2>&1); then
    printf '%s\n' "$output" | tail -n 20 >&2
    error "failed: $sentence"
  fi
  success "$sentence"
}

# the command has to fail and say the text
check_fails() {
  local sentence=$1 text=$2 output
  shift 2
  if output=$("$@" 2>&1); then
    printf '%s\n' "$output" | tail -n 20 >&2
    error "failed: $sentence, it went through"
  fi
  if ! grep -qF -- "$text" <<<"$output"; then
    printf '%s\n' "$output" | tail -n 20 >&2
    error "failed: $sentence, it stopped without saying \"$text\""
  fi
  success "$sentence"
}

# for what the cluster gets to in its own time
wait_for() {
  local sentence=$1 seconds=$2 output deadline
  shift 2
  deadline=$((SECONDS + seconds))
  until output=$("$@" 2>&1); do
    if [ "$SECONDS" -ge "$deadline" ]; then
      printf '%s\n' "$output" | tail -n 20 >&2
      error "failed after ${seconds}s: $sentence"
    fi
    sleep 5
  done
  success "$sentence"
}

snapshot_exists() { [ -d "$out/snapshots/$1" ]; }

start() {
  harness restore "$1"
  # the copy still links files the restore took out of the overlay
  harness stage
  mkdir -p "$out/scenario"
}

# a value from the staged copy's tofu config, never one under var.secrets
tf_value() { in_test_env tofu console -lock=false 2>/dev/null <<<"$1" | tail -n 1 | jq -r .; }

# edits the test environment's copy of a file, as a runbook step edits the repository's. An overlay file is edited in
# place. A tracked file's edit is kept as a sed script that every refresh replays onto the checkout's current version, so
# a restore never brings back an old copy of the whole file. A script that changes nothing fails, a renamed line in the
# config would otherwise leave the scenario testing something else.
config_edit() {
  local file=$1 script=$2
  if sed -e "$script" "$out/root/$file" | cmp -s - "$out/root/$file"; then
    error "editing $file with '$script' changes nothing"
  fi
  if [ -e "$out/overlay/$file" ]; then
    sed -i -e "$script" "$out/overlay/$file"
  else
    mkdir -p "$(dirname "$out/edits/$file")"
    printf '%s\n' "$script" >>"$out/edits/$file.sed"
  fi
  info "edited $file: $script"
  harness stage
}

# back to the rendered file, or to the checkout's for a tracked one
config_revert() {
  local file=$1
  if [ -e "$out/rendered/$file" ]; then
    cp "$out/rendered/$file" "$out/overlay/$file"
  else
    rm -f "$out/edits/$file.sed"
  fi
  info "reverted $file"
  harness stage
}

members() { in_test_env incus cluster list -f csv -c n; }

member_is() {
  local status
  status=$(in_test_env incus cluster list -f csv -c n,s | awk -F, -v m="$1" '$1 == m { print $2 }')
  echo "$1 is ${status:-not a member}"
  [ "$status" = "$2" ]
}

# each negative check fails when its query does, or a cluster that doesn't answer would pass it
not_member() {
  local members
  members=$(members) || return 1
  if grep -qxF "$1" <<<"$members"; then
    echo "$1 is still a member"
    return 1
  fi
}

no_state_entries() {
  local entries
  entries=$(in_test_env tofu state list) || return 1
  entries=$(grep -F "[\"$1\"]" <<<"$entries" || true)
  printf '%s\n' "$entries"
  [ -z "$entries" ]
}

# LINSTOR's JSON holds the DRBD secrets, it only ever goes through jq
linstor_json() { in_test_env incus exec linstor-controller -- linstor -m --output-version v1 "$@"; }

satellite_is() {
  local nodes
  nodes=$(linstor_json node list) || return 1
  jq -r --arg n "$1" '.[0][] | select(.name == $n) | "\(.name) is \(.connection_status)"' <<<"$nodes"
  jq -e --arg n "$1" --arg s "$2" '.[0] | any(.name == $n and .connection_status == $s)' <<<"$nodes" >/dev/null
}

not_satellite() {
  local nodes
  nodes=$(linstor_json node list) || return 1
  if jq -e --arg n "$1" '.[0] | any(.name == $n)' <<<"$nodes" >/dev/null; then
    echo "LINSTOR still lists $1"
    return 1
  fi
}

has_nvme_pool() {
  linstor_json storage-pool list |
    jq -e --arg n "$1" '.[0] | any(.node_name == $n and .storage_pool_name == "nvme")' >/dev/null
}

# a failed join leaves nothing behind
not_joined() {
  not_member "$1" && not_satellite "$1" && no_remote "$1"
}

no_remote() {
  local remotes
  remotes=$(in_test_env incus remote list -f csv -c n) || return 1
  if grep -qxF "$1" <<<"$remotes"; then
    echo "there's still a remote named $1"
    return 1
  fi
}

# what the nightly backup holds, the running controller exports it like the export-linstor hook, and it only ever goes
# to a file, it holds the DRBD secrets
linstor_export() {
  in_test_env incus exec linstor-controller -- rm -f /var/lib/linstor/scenario.json
  in_test_env incus exec linstor-controller -- linstor controller export-db scenario >/dev/null
  in_test_env incus exec linstor-controller -- cat /var/lib/linstor/scenario.json >"$out/scenario/linstor.json"
  in_test_env incus exec linstor-controller -- rm -f /var/lib/linstor/scenario.json
  if [ ! -s "$out/scenario/linstor.json" ]; then error "the LINSTOR controller exported an empty database"; fi
  info "exported the LINSTOR database, as the nightly backup would"
}

# the probe stands in for an app: a container with a LINSTOR volume holding a marker, and a network through OVN
probe_create() {
  local node=$1
  in_test_env incus storage volume create linstor probe-data size=64MiB >/dev/null
  in_test_env incus launch "$probe_image" probe --target "$node" >/dev/null
  in_test_env incus storage volume attach linstor probe-data probe data /data
  # a node that dies loses what's still in its page cache, as a real machine would
  in_test_env incus exec probe -- sh -c "echo '$probe_marker' > /data/marker && sync"
  info "the probe runs on $node, with a marker on its LINSTOR volume"
}

probe_location() { in_test_env incus list -f csv -c n,L | awk -F, '$1 == "probe" { print $2 }'; }
probe_status() { in_test_env incus list -f csv -c n,s | awk -F, '$1 == "probe" { print $2 }'; }

# a snapshot stops every member at once, and a member whose DRBD volume is in use hangs on its way down
probe_stop() { if [ "$(probe_status)" = RUNNING ]; then in_test_env incus stop probe; fi; }

probe_has_marker() {
  local marker
  marker=$(in_test_env incus exec probe -- cat /data/marker)
  echo "the marker says: $marker"
  [ "$marker" = "$probe_marker" ]
}

# the probe on the node: launched there with its volume when its node is gone, as tofu would for an app, moved there
# otherwise
probe_on() {
  local node=$1 location gateway
  location=$(probe_location)
  if [ -z "$location" ]; then
    in_test_env incus create "$probe_image" probe --target "$node" >/dev/null
    in_test_env incus storage volume attach linstor probe-data probe data /data
  elif [ "$location" != "$node" ]; then
    probe_stop
    in_test_env incus move probe --target "$node"
  fi
  if [ "$(probe_status)" != RUNNING ]; then in_test_env incus start probe; fi
  gateway=$(tf_value 'split("/", var.router.gateway)[0]')
  check "the probe runs on $node" test "$(probe_location)" = "$node"
  wait_for "the probe's marker is still there" 60 probe_has_marker
  wait_for "the probe reaches the test LAN's gateway through OVN" 120 \
    in_test_env incus exec probe -- ping -c 1 -W 2 "$gateway"
}

plan_is_clean() {
  local plan status=0
  plan=$(harness plan -detailed-exitcode -no-color 2>&1) || status=$?
  grep -E '^ +# |^Plan:|^No changes|Error' <<<"$plan" || true
  [ "$status" -eq 0 ]
}

# replicas of the probe's volume that hold its data in sync, diskless ones only reach it over the network
probe_replicas() {
  local definition resources count
  definition=$(linstor_json resource-definition list |
    jq -r '.[0][] | select(.props["Aux/Incus/name"]? // "" | endswith("probe-data")) | .name')
  resources=$(linstor_json resource list)
  count=$(jq --arg d "$definition" '[.[0][] | select(.name == $d and (.flags // [] | index("DISKLESS") | not)
    and all(.volumes[]?; .state.disk_state == "UpToDate"))] | length' <<<"$resources")
  echo "the probe's volume has $count replicas in sync"
  [ "$count" -eq "$1" ]
}

# the node's certificate trusted under its FQDN, as a join that failed halfway leaves it, prints that name
trust_as_failed_join() {
  local node=$1 address name
  address=$(tf_value "local.nodes[\"$node\"].address")
  name=$node.$(tf_value var.public_domain)
  in_test_env incus remote add "$node-stale" "https://$address:8443" --accept-certificate >/dev/null
  in_test_env incus query "$node-stale:/1.0" | jq -r .environment.certificate >"$out/scenario/$node.crt"
  in_test_env incus remote remove "$node-stale"
  in_test_env incus config trust add-certificate "$out/scenario/$node.crt" --name "$name" >&2
  info "trusted $node's certificate as $name, as a failed join leaves it"
  echo "$name"
}

not_trusted() {
  local trusted
  trusted=$(in_test_env incus config trust list -f csv -c n) || return 1
  if grep -qxF "$1" <<<"$trusted"; then
    echo "a certificate named $1 is still trusted"
    return 1
  fi
}

remote_lists() {
  local address cluster remotes
  address=$(tf_value "local.nodes[\"$1\"].address")
  cluster=$(tf_value var.cluster.name)
  remotes=$(in_test_env incus remote list -f json)
  jq -r --arg c "$cluster" '.[$c].Addrs // [] | join(" ")' <<<"$remotes"
  jq -e --arg c "$cluster" --arg url "https://$address:8443" '.[$c].Addrs | index($url)' <<<"$remotes" >/dev/null
}

# a spare's directory joins the overlay, as a new machine's joins incus/ in the repository
add_node_directory() {
  mkdir -p "$out/overlay/incus"
  cp -R "$out/spares/incus/$1" "$out/overlay/incus/"
  info "added incus/$1/"
  harness stage
}
