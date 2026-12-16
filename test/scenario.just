# The rehearsals of maintenance.md, scripted: each starts from a snapshot, runs the runbook's steps unattended and stops
# at the first check that fails, leaving the test cluster as it was for a look.

import '../common.just'

set working-directory := '..'

test_out := absolute_path(env('TEST_OUT', module_directory() / 'out'))

scenario := 'out=' + quote(test_out) + "\n" + \
  'harness_cmd=(' + quote(just_executable()) + ' --justfile ' + quote(justfile()) + ' test)' + "\n" + \
  '. ' + quote(source_directory() / 'scenario.sh')

[doc('list the scenarios (default)')]
@help:
    just --justfile {{ quote(justfile()) }} --list test::scenario --unsorted --no-aliases

[arg('node', help='Node to lose, node-1 to node-4')]
[doc('a node dies for good and the cluster recovers as maintenance.md says, kept as the snapshot <node>-lost')]
lose-node node:
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    {{ scenario }}
    node={{ quote(node) }}

    step "start from bootstrapped, with the probe on $node and the LINSTOR database exported as the nightly backup does"
    start bootstrapped
    probe_create "$node"
    wait_for "the probe's volume has three replicas in sync" 120 probe_replicas 3
    linstor_export

    check_fails "remove refuses $node while it's online" "only an OFFLINE node" \
      in_test_env just bootstrap remove "$node" --yes

    step "$node dies"
    harness lose "$node"
    wait_for "$node shows up as OFFLINE" 180 member_is "$node" OFFLINE
    check_fails "tofu can't plan while $node is offline" "All cluster members must be online" harness plan -no-color

    step "remove $node from the cluster, the tofu state, OVN and LINSTOR"
    in_test_env just bootstrap remove "$node" --yes
    check "$node is no longer a member" not_member "$node"
    check "the tofu state has no entry for $node" no_state_entries "$node"
    mapfile -t members < <(members)

    centrals=" $(tf_value 'join(" ", keys(var.ovn.central))') "
    if [[ $centrals == *" $node "* ]]; then
      for member in "${members[@]}"; do
        if [[ $centrals != *" $member "* ]]; then spare=$member; fi
      done
      step "move $node's OVN central to ${spare:?no member is without a central}, the member without one"
      config_edit environment.auto.tfvars "s/^    $node = /    $spare = /"
    fi

    if [ "$(tf_value local.linstor_target)" = "$node" ]; then
      step "bring the LINSTOR controller back on ${members[0]} from the export"
      config_edit main.tf "s/linstor_target = local.nodes.$node.name/linstor_target = local.nodes.${members[0]}.name/"
      in_test_env tofu apply -auto-approve -input=false -target=module.linstor.incus_instance.linstor_controller
      # relative, as typed from the repository's root
      in_test_env just backup restore-linstor --file ../scenario/linstor.json --yes
      step "remove $node again, now that the controller answers"
      in_test_env just bootstrap remove "$node" --yes
    fi

    if grep -qF "target       = \"$node\"" storage_volumes.tf; then
      step "point the volumes on $node's own pools at ${members[-1]}"
      config_edit storage_volumes.tf "s/target       = \"$node\"/target       = \"${members[-1]}\"/"
    fi

    step "apply, the instances come back on the other members"
    harness apply
    harness wait
    check "LINSTOR no longer lists $node" not_satellite "$node"
    probe_on "${members[0]}"
    check "the plan is clean" plan_is_clean

    step "keep the cluster without $node as the snapshot $node-lost"
    probe_stop
    harness snapshot "$node-lost"
    success "lose-node $node passed"

[arg('node', help='Node to rebuild, node-1 to node-3')]
[doc('the lost node is reinstalled and joins again as maintenance.md says, starting from the snapshot <node>-lost')]
rebuild-node node:
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}
    {{ scenario }}
    node={{ quote(node) }}

    step "start from $node-lost"
    if snapshot_exists "$node-lost"; then
      start "$node-lost"
    else
      harness scenario lose-node "$node"
    fi

    step "reinstall $node"
    harness install "$node"

    step "join refuses a LINSTOR drive that is the boot drive, before changing anything"
    boot_drive=$(tf_value "local.nodes[\"$node\"].boot_drive")
    config_edit "incus/$node/node.yml" "s|^\"linstor_drive\": .*|\"linstor_drive\": \"$boot_drive\"|"
    check_fails "the join stops on the boot drive" "is the boot drive" in_test_env just bootstrap join "$node" --yes
    check "nothing changed: $node isn't a member, has no satellite and no remote" not_joined "$node"
    config_revert "incus/$node/node.yml"

    step "join stops at its first question when nobody answers"
    check_fails "the join stops at the certificate question" "Certificate fingerprint" \
      in_test_env just bootstrap join "$node" </dev/null
    check "nothing changed: $node isn't a member, has no satellite and no remote" not_joined "$node"

    step "join $node, with its certificate left trusted by a join that failed halfway"
    stale=$(trust_as_failed_join "$node")
    in_test_env just bootstrap join "$node" --yes
    check "$node is ONLINE" member_is "$node" ONLINE
    check "the certificate the failed join left is gone" not_trusted "$stale"

    step "apply, it imports $node's pools and networks"
    harness apply
    harness wait
    check "the plan is clean" plan_is_clean
    wait_for "the probe's volume has three replicas in sync again" 300 probe_replicas 3
    probe_on "$node"
    check "a second join finds everything done" in_test_env just bootstrap join "$node" --yes

    if [ -n "$(find "$out/edits" -name '*.sed' -print -quit)" ]; then
      step "back to the checkout's config, the targets on $node again"
      while IFS= read -r -d '' script; do
        file=${script#"$out/edits/"}
        config_revert "${file%.sed}"
      done < <(find "$out/edits" -name '*.sed' -print0)
      harness apply
      check "the plan is clean" plan_is_clean
    fi
    probe_stop
    success "rebuild-node $node passed"

[doc('a fifth node, never part of the cluster, gets its directory, is installed and joins')]
add-node:
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    {{ scenario }}
    node='node-5'

    step "start from bootstrapped, with the probe on node-1"
    start bootstrapped
    probe_create node-1

    step "$node gets its directory in incus/, as a new machine does"
    add_node_directory "$node"
    check "a node directory alone changes nothing" plan_is_clean

    step "install $node and join it"
    harness install "$node"
    in_test_env just bootstrap join "$node" --yes

    step "apply, it imports $node's pools and networks"
    harness apply
    harness wait
    check "$node is ONLINE" member_is "$node" ONLINE
    check "LINSTOR's satellite on $node is ONLINE" satellite_is "$node" ONLINE
    check "$node has its nvme pool in LINSTOR" has_nvme_pool "$node"
    check "the cluster remote lists $node" remote_lists "$node"
    check "the plan is clean" plan_is_clean
    probe_on "$node"
    check "a second join finds everything done" in_test_env just bootstrap join "$node" --yes
    probe_stop
    success "add-node passed"

[doc('every scenario in order, then back to bootstrapped')]
all:
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    {{ scenario }}
    started=$SECONDS

    for run in 'lose-node node-1' 'rebuild-node node-1' 'lose-node node-4' 'add-node'; do
      read -ra args <<<"$run"
      begin=$SECONDS
      harness scenario "${args[@]}"
      info "$run took $(((SECONDS - begin) / 60)) minutes"
    done

    step "back to bootstrapped for the next run"
    harness restore bootstrapped
    success "every scenario passed in $(((SECONDS - started) / 60)) minutes"
