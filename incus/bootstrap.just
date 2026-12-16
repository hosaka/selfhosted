# Sets up the cluster from scratch, the steps are in the order they run.

import '../common.just'

just := just_executable() + ' --justfile ' + quote(justfile())

# what's wrong with the LINSTOR drive a node.yml names, given the node's IncusOS storage, nothing when it's free
linstor_drive_problem := '''
  (.state.drives | map(select(.id == $drive)) | first) as $found
  | if $found == null then "\($drive) from node.yml is missing"
    elif $found.boot then "\($drive) from node.yml is the boot drive"
    elif ($found.member_pool // "") != "" then "\($drive) from node.yml is in pool \($found.member_pool)"
    else empty end'''

set working-directory := '..'

[doc('list the steps (default)')]
@help:
    just --justfile {{ quote(justfile()) }} --list bootstrap --unsorted --no-aliases

[doc('generate the passphrase that encrypts state and plans, only once')]
passphrase: (onpath 'age') (onpath 'openssl')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    # a new passphrase can't decrypt the existing state
    if [ -e state.key.age ]; then
      error "state.key.age already exists, replacing it would make the state unreadable"
    fi

    # piped straight into age, the passphrase is never shown or written to disk
    openssl rand -base64 48 | tr -d '\n' | age --encrypt --armor --recipients-file recipients.txt --output state.key.age
    success "created state.key.age"

[arg('node', help='Node to build the image for, a directory in incus/ with its seed files, every incus/node-* when empty')]
[arg('format', long='format', pattern='iso|img', help='Image format')]
[arg('source', long='image', help='A local IncusOS image of that format to build from instead of downloading the newest stable one')]
[doc('build the IncusOS image a node installs from, every node by default')]
image node='' format='img' source='': _flasher-tool (onpath 'flasher-tool') (onpath 'tar')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    nodes={{ quote(node) }}
    if [ -z "$nodes" ]; then
      for dir in incus/node-*/; do nodes+=" $(basename "$dir")"; done
    fi
    source={{ quote(source) }}
    if [ -n "$source" ] && [[ $source != *.{{ format }} ]]; then
      error "$source isn't an .{{ format }} image, pass --format to match it"
    fi

    for node in $nodes; do
      if [ ! -d "incus/$node" ]; then
        error "incus/$node/ doesn't exist, nodes are: $(cd incus && echo node-*)"
      fi

      apps=incus
      if [ -f "incus/$node/applications.yml" ]; then
        apps=incus/$node
      fi

      # flasher-tool takes regular files only, seeds may be links to the test harness' own
      tar -cvf "seed-$node.tar" --dereference --directory=incus/ incus.yml update.yml
      tar -rvf "seed-$node.tar" --dereference --directory="$apps"/ applications.yml
      tar -rvf "seed-$node.tar" --dereference --directory="incus/$node/" install.yml network.yml services.yml
      if [ -n "$source" ]; then
        cp --reflink=auto "$source" "incus-os-$node.{{ format }}"
        flasher-tool --image="incus-os-$node.{{ format }}" --seed="seed-$node.tar"
      else
        flasher-tool --channel=stable --format={{ format }} --seed="seed-$node.tar"
        mv IncusOS_*.{{ format }} "incus-os-$node.{{ format }}"
      fi
      rm "seed-$node.tar"
    done

[arg('target', pattern='/dev/.*', help='Target block device')]
[arg('image', pattern='.*\.img|.*\.iso', help='Path to IncusOS image')]
[doc('flash an IncusOS image to a USB drive')]
flash image target:
    {{ sudo }} dd bs=4M if={{ image }} of={{ target }} status=progress oflag=sync

[arg('yes', long='yes', value='true', help="Accept the nodes' certificates and join them without asking")]
[doc('form the cluster from incus/node-*/ once the nodes run IncusOS')]
cluster yes='false': (onpath 'incus') (onpath 'tofu')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    # the cluster name, then each node's name and address, the console prints warnings before them
    read -ra fields < <(tofu console -lock=false 2>/dev/null <<'EOF' | tail -n 1 | tr -d '"'
    join(" ", concat([var.cluster.name], flatten([for name, node in local.nodes : [name, node.address]])))
    EOF
    ) || true
    if [ ${#fields[@]} -lt 3 ]; then
      error "couldn't read the nodes, decrypt and init first"
    fi
    name=${fields[0]} nodes=() addresses=()
    for ((i = 1; i < ${#fields[@]}; i += 2)); do
      nodes+=("${fields[i]}")
      addresses+=("${fields[i + 1]}")
    done

    yes={{ yes }}
    accept=()
    if [ "$yes" = true ]; then accept=(--accept-certificate); fi
    set -x

    # add individual nodes first
    for i in "${!nodes[@]}"; do
      incus remote add "${nodes[i]}" "${addresses[i]}" "${accept[@]}"
    done
    # enable cluster and set it as default
    incus config set "${nodes[0]}": cluster.https_address="${addresses[0]}":8443
    incus cluster enable "${nodes[0]}": "${nodes[0]}"
    incus remote add "$name" "${addresses[0]}" "${accept[@]}"
    incus remote switch "$name"
    # join the remaining nodes
    for node in "${nodes[@]:1}"; do
      {{ just }} bootstrap::_join "$node" "$yes"
    done
    # remove individual nodes
    for node in "${nodes[@]}"; do
      incus remote remove "$node"
    done
    {{ just }} bootstrap remote

[arg('yes', long='yes', value='true', help="Create new pools without asking")]
[doc("create the nodes' IncusOS storage pools and volumes from incus/<node>/node.yml")]
storage yes='false': (onpath 'incus') (onpath 'tofu') (onpath 'yq') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    # each node's zpools and volumes, the console prints warnings before them
    layout=$(tofu console -lock=false 2>/dev/null <<'EOF' | tail -n 1 | jq -r . 2>/dev/null
    jsonencode({
      for name, node in local.nodes : name => {
        zpools  = node.zpools
        volumes = [
          for source in values(node.sources) : {
            pool = split("/", source)[0]
            name = split("/", source)[1]
            use  = "incus"
          }
        ]
      }
    })
    EOF
    ) || true
    if ! jq -e 'length > 0' <<<"${layout:-null}" >/dev/null 2>&1; then
      error "couldn't read the nodes, decrypt and init first"
    fi
    mapfile -t nodes < <(jq -r 'keys[]' <<<"$layout")

    yes={{ yes }}
    show() { incus admin os system storage show --target "$1" | yq -o=json; }
    want() { jq -c --arg node "$1" --arg key "$2" '.[$node][$key]' <<<"$layout"; }
    # the node's zpools that it doesn't have yet
    new_pools() {
      jq -c --argjson want "$(want "$1" zpools)" \
        '[.config.pools[]?.name] as $have | $want[] | select(.name as $name | $have | index($name) | not)'
    }

    # refuse before changing any node when a new pool's drive is missing or in use
    for node in "${nodes[@]}"; do
      storage=$(show "$node")
      problems=$(new_pools "$node" <<<"$storage" | jq -r --argjson drives "$(jq '.state.drives' <<<"$storage")" '
        .name as $pool | .devices[] | . as $id | ($drives | map(select(.id == $id)) | first) as $drive
        | if $drive == null then "\($id) for pool \($pool) is missing"
          elif $drive.boot then "\($id) for pool \($pool) is the boot drive"
          elif ($drive.member_pool // "") != "" then "\($id) for pool \($pool) is in pool \($drive.member_pool)"
          else empty end')
      if [ -n "$problems" ]; then error "$node: $problems"; fi
    done

    changed=false
    for node in "${nodes[@]}"; do
      storage=$(show "$node")

      mapfile -t pools < <(new_pools "$node" <<<"$storage")
      for pool in "${pools[@]}"; do
        name=$(jq -r .name <<<"$pool")
        mapfile -t devices < <(jq -r '.devices[]' <<<"$pool")
        if [ "$yes" != true ] && ! yono "create pool $name on $node from ${devices[*]}?"; then
          error "didn't create pool $name on $node"
        fi
        # no wipe: a pool IncusOS hasn't imported (its key went with a reinstall) leaves its drives looking
        # free, and zpool create refuses drives that carry a pool's label, wipe-drive by hand to reuse one
        # a PUT creates or updates only the pools it lists, and sets the schedules
        jq --argjson pool "$pool" '{config: (.config | .pools = [$pool])}' <<<"$storage" |
          incus admin os system storage edit --target "$node"
        success "$node: created pool $name"
        changed=true
      done

      mapfile -t volumes < <(show "$node" | jq -c --argjson want "$(want "$node" volumes)" '
        [.config.pools[]? | .name as $pool | .volumes[]? | "\($pool)/\(.name)"] as $have
        | $want[] | select("\(.pool)/\(.name)" as $id | $have | index($id) | not)')
      for volume in "${volumes[@]}"; do
        incus admin os system storage create-volume --target "$node" -d "$volume"
        success "$node: created volume $(jq -r '"\(.pool)/\(.name)"' <<<"$volume")"
        changed=true
      done
    done

    if [ "$changed" = false ]; then success "every pool and volume already exists"; fi

[arg('args', help='Passed to tofu apply')]
[doc('apply the base resources: projects, networks, storage and profiles')]
server *args: (onpath 'tofu')
    # one resource at a time: members creating instances at once from an image the cluster didn't have yet
    # have left one of them with an empty copy, which Incus kept using until the image was deleted
    tofu apply -parallelism=1 -var bootstrap=true -target=null_resource.post_server {{ args }}

[arg('yes', long='yes', value='true', help='Wipe the drives for the LINSTOR pools without asking')]
[doc('create the LINSTOR storage pools and controller')]
linstor yes='false': (onpath 'incus') (onpath 'tofu') (onpath 'yq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    # the nodes whose node.yml names a LINSTOR drive, the others run diskless satellites
    read -ra NODES < <(tofu console -lock=false 2>/dev/null <<'EOF' | tail -n 1 | tr -d '"'
    join(" ", [for name, node in local.nodes : name if node.linstor_drive != null])
    EOF
    ) || true
    if [ ${#NODES[@]} -eq 0 ]; then
      error "couldn't read the nodes with a linstor_drive, decrypt and init first"
    fi
    {{ just }} bootstrap::_linstor-drives {{ yes }} "${NODES[@]}"

    # every member runs a satellite, the ones without a drive for diskless volumes
    mapfile -t members < <(incus cluster list -f csv -c n)
    for member in "${members[@]}"; do
      incus admin os service show linstor --target "$member" \
        | yq '.config.enabled = true' \
        | incus admin os service edit linstor --target "$member"
    done

    # the controller has to run the satellites' LINSTOR version, which the pin keeps through reboots
    tofu apply -auto-approve -var bootstrap=true -target=null_resource.os_linstor_pin
    version=$({{ just }} os::_staged "${members[0]}")
    tofu apply -auto-approve -var bootstrap=true -var linstor_controller_version="$version" \
      -target=module.linstor.null_resource.post_linstor_controller

    for node in "${NODES[@]}"; do
      incus exec linstor-controller -- \
        linstor storage-pool create zfsthin "$node" nvme nvme/linstor || true
    done

    tofu apply -auto-approve -var bootstrap=true -var linstor_controller_version="$version" \
      -target=module.linstor.null_resource.post_linstor

[arg('node', pattern='node-[0-9]+', help='Node to join, a directory in incus/ with its seed files')]
[arg('yes', long='yes', value='true', help="Accept the node's certificate, join it and wipe its LINSTOR drive without asking")]
[doc('join a freshly installed node to the running cluster, with LINSTOR, then run a plain tofu apply')]
join node yes='false': (onpath 'incus') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    info=$({{ just }} bootstrap::_node {{ node }})
    cluster=$(jq -r .cluster <<<"$info") member=$(jq -r .member <<<"$info") address=$(jq -r .address <<<"$info")
    linstor_drive=$(jq -r '.linstor_drive // empty' <<<"$info")
    yes={{ yes }}
    controller() { incus exec "$cluster:linstor-controller" -- "$@"; }

    members=$(incus cluster list "$cluster": -f csv -c n)
    if grep -qxF "$member" <<<"$members"; then
      info "$member is already a member of $cluster"
    else
      url=https://$address:8443
      existing=$(incus remote list -f json | jq -r --arg m "$member" '.[$m].Addrs // [] | join(" ")')
      if [ -n "$existing" ] && [ "$existing" != "$url" ]; then
        error "a remote named $member already points at $existing, remove it first"
      fi
      trap 'incus remote remove "$member" 2>/dev/null || true' EXIT
      if [ -z "$existing" ]; then
        accept=()
        if [ "$yes" = true ]; then accept=(--accept-certificate); fi
        incus remote add "$member" "$url" "${accept[@]}"
      fi
      if incus query "$member:/1.0/cluster" | jq -e .enabled >/dev/null; then
        error "$member is clustered but not a member of $cluster, reinstall it first"
      fi

      # Incus creates a missing dataset for a pool's source, but not the zpool it sits on
      storage=$(incus query "$member:/os/1.0/system/storage")
      have=$(jq -c '[.config.pools[]?.name]' <<<"$storage")
      missing=$(jq -r --argjson have "$have" '[.config["storage-pool"][].source | select(contains("/"))
        | split("/")[0] | select(. as $p | $have | index($p) | not)] | unique | join(", ")' <<<"$info")
      if [ -n "$missing" ]; then
        error "$member has no $missing zpool, which its storage pools need, create or import it on $member first"
      fi
      if [ -n "$linstor_drive" ] && ! jq -e '.config.pools[]? | select(.name == "nvme")' <<<"$storage" >/dev/null; then
        problem=$(jq -r --arg drive "$linstor_drive" {{ quote(linstor_drive_problem) }} <<<"$storage")
        if [ -n "$problem" ]; then error "$member: $problem"; fi
      fi

      # a fresh install runs the newest stable IncusOS, and a join needs the same Incus and LINSTOR everywhere
      incus_version() { jq -r '"\(.environment.server_version) (\(.api_extensions | length) API extensions)"'; }
      node_incus=$(incus query "$member:/1.0" | incus_version)
      cluster_incus=$(incus query "$cluster:/1.0" | incus_version)
      node_linstor=$(incus query "$member:/os/1.0/applications/incus-linstor" |
        jq -r '.state.friendly_version | split(" ")[0]')
      cluster_linstor=$({{ just }} os::_controller-version)
      forward="roll the cluster forward first: just os stage, then just os update"
      if [ "$node_incus" != "$cluster_incus" ]; then
        error "$member runs Incus $node_incus but $cluster runs $cluster_incus, $forward"
      fi
      if [ "$node_linstor" != "$cluster_linstor" ]; then
        error "$member runs LINSTOR $node_linstor but the controller runs $cluster_linstor, $forward"
      fi

      {{ just }} bootstrap::_member-config "$cluster" "$(jq -c .config <<<"$info")" >/dev/null
      if [ "$yes" != true ] && ! yono "join $member to $cluster? anything Incus has on it is lost"; then
        error "didn't join $member"
      fi

      incus query "$member:/os/1.0/services/linstor" | jq -c '{config: (.config | .enabled = true)}' |
        incus query -X PUT "$member:/os/1.0/services/linstor" --data-file - >/dev/null
      incus config set "$member": \
        storage.linstor.controller_connection="$(incus config get "$cluster": storage.linstor.controller_connection)"
      # Incus never registers satellites, joining fails until LINSTOR knows the member
      if ! controller linstor -m --output-version v1 node list |
        jq -e --arg m "$member" '.[0] | any(.name == $m)' >/dev/null; then
        controller linstor node create "$member" "$address" --node-type satellite
      fi
      # the satellite starts with its service, and joining fails to create the linstor pool while it's offline
      deadline=$((SECONDS + 120))
      until controller linstor -m --output-version v1 node list |
        jq -e --arg m "$member" '.[0] | any(.name == $m and .connection_status == "ONLINE")' >/dev/null; do
        if [ "$SECONDS" -ge "$deadline" ]; then error "LINSTOR's satellite on $member isn't online after 2 minutes"; fi
        sleep 3
      done

      {{ just }} bootstrap::_join {{ node }} true
    fi

    if [ -n "$linstor_drive" ]; then
      {{ just }} bootstrap::_linstor-drives "$yes" "$member"
      if ! controller linstor -m --output-version v1 storage-pool list |
        jq -e --arg m "$member" '.[0] | any(.node_name == $m and .storage_pool_name == "nvme")' >/dev/null; then
        controller linstor storage-pool create zfsthin "$member" nvme nvme/linstor
      fi
    fi
    # replicas that went with the old node only come back when asked
    controller linstor resource-group adjust linstor

    {{ just }} bootstrap remote
    success "$member is in $cluster, run a plain tofu apply to import its pools and networks"

[arg('node', pattern='node-[0-9]+', help='Node to remove, a directory in incus/')]
[arg('yes', long='yes', value='true', help='Remove it from the cluster without asking')]
[doc("remove a node that's lost for good from the cluster, the tofu state, OVN and LINSTOR, again until all is done")]
remove node yes='false': (onpath 'incus') (onpath 'tofu') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    # the console prints warnings before the value
    info=$(tofu console -lock=false 2>/dev/null <<'EOF' | tail -n 1 | jq -r . 2>/dev/null
    jsonencode({
      cluster = var.cluster.name
      member  = local.nodes["{{ node }}"].name
      address = local.nodes["{{ node }}"].address
      central = try(var.ovn.central["{{ node }}"], "")
    })
    EOF
    ) || true
    if ! jq -e .member <<<"${info:-null}" >/dev/null; then
      error "couldn't read {{ node }}, it needs a directory in incus/, decrypt and init first"
    fi
    cluster=$(jq -r .cluster <<<"$info") member=$(jq -r .member <<<"$info") central=$(jq -r .central <<<"$info")
    address=$(jq -r .address <<<"$info")
    yes={{ yes }}

    status=$(incus cluster list "$cluster": -f csv -c n,s | awk -F, -v m="$member" '$1 == m { print $2 }')
    if [ -n "$status" ] && [ "$status" != OFFLINE ]; then
      error "$member is $status, only an OFFLINE node that won't come back gets removed"
    fi
    # back up after it was removed, or reinstalled to join again, its OVN chassis and satellite are in use
    if timeout 5 bash -c ">/dev/tcp/$address/8443" 2>/dev/null; then
      error "$member answers at $address, only a node that won't come back gets removed"
    fi
    if [ -n "$status" ]; then
      if [ "$yes" != true ] &&
        ! yono "remove $member from $cluster? every instance and local volume Incus had on it is deleted"; then
        error "didn't remove $member"
      fi
      incus cluster remove --force --yes "$cluster:$member"
    fi
    {{ just }} bootstrap remote

    # refreshing them fails without the member, and destroying a *_per_node entry would delete the whole pool or network
    state=$(tofu state list)
    mapfile -t entries < <(grep -F "[\"$member\"]" <<<"$state" || true)
    if [ ${#entries[@]} -gt 0 ]; then tofu state rm "${entries[@]}"; fi

    running=$(incus list "$cluster": -f json ovn-central- | jq -c '[.[] | select(.status == "Running")
      | {name, addresses: [.state.network[]?.addresses[]?.address]}]')
    through=$(jq -r '.[0].name // empty' <<<"$running")
    if [ -z "$through" ]; then error "no OVN central is running"; fi
    ovn() { incus exec "$cluster:$through" -- "$@"; }

    # the raft clusters keep waiting for the lost central, until a new one takes its address after the config moved it
    if [ -n "$central" ] && ! jq -e --arg a "$central" 'any(.[]; .addresses | index($a))' <<<"$running" >/dev/null; then
      for db in nb:OVN_Northbound:6643 sb:OVN_Southbound:6644; do
        IFS=: read -r short name port <<<"$db"
        ctl=/var/run/ovn/ovn${short}_db.ctl
        status=$(ovn ovs-appctl -t "$ctl" cluster/status "$name")
        if grep -qF "tcp:$central:$port" <<<"$status"; then
          ovn ovs-appctl -t "$ctl" cluster/kick "$name" "tcp:$central:$port"
          info "kicked $member's central from $name"
        fi
      done
    fi
    # with the central already moved in the config, its address no longer says which raft server was the node's
    for db in nb:OVN_Northbound:6643 sb:OVN_Southbound:6644; do
      IFS=: read -r short name port <<<"$db"
      ctl=/var/run/ovn/ovn${short}_db.ctl
      status=$(ovn ovs-appctl -t "$ctl" cluster/status "$name")
      mapfile -t servers < <(grep -oE "tcp:[0-9.]+:$port" <<<"$status" | sort -u)
      for server in "${servers[@]}"; do
        address=${server#tcp:}
        if ! jq -e --arg a "${address%:*}" 'any(.[]; .addresses | index($a))' <<<"$running" >/dev/null; then
          warning "$name still lists $server, which no running central has, kick it if it won't come back:"
          warning "incus exec $cluster:$through -- ovs-appctl -t $ctl cluster/kick $name $server"
        fi
      done
    done

    # its chassis keeps the node's address, and a rebuilt node can't register its own until it's gone
    chassis=$(ovn ovn-sbctl --no-leader-only --format=json --columns=name,hostname list Chassis |
      jq -r --arg m "$member" '.data[] | select(.[1] == $m or (.[1] | startswith($m + "."))) | .[0]')
    for name in $chassis; do
      ovn ovn-sbctl --no-leader-only chassis-del "$name"
      info "deleted $member's OVN chassis"
    done

    left() {
      info "left to you, then apply: point what names $member at other members"
      grep -nE "local\.nodes\.{{ node }}([^0-9]|\$)|\"$member\"" main.tf storage_volumes.tf |
        grep -vE '^[^:]+:[0-9]+: *#' >&2 || true
      if [ -n "$central" ]; then info "and move its central in ovn.central to the member without one"; fi
    }
    if ! nodes=$(incus exec "$cluster:linstor-controller" -- linstor -m --output-version v1 node list 2>/dev/null); then
      warning "the LINSTOR controller doesn't answer, run this again once it's back, to tell LINSTOR $member is lost"
      left
      exit 0
    fi
    satellite=$(jq -r --arg m "$member" '.[0][] | select(.name == $m) | .connection_status' <<<"$nodes")
    if [ "$satellite" = ONLINE ]; then
      error "LINSTOR's satellite on $member is ONLINE, it only loses a node it can't reach"
    elif [ -n "$satellite" ]; then
      incus exec "$cluster:linstor-controller" -- linstor node lost "$member"
    fi
    success "$member is out of $cluster, its tofu state, OVN and LINSTOR"
    left

[doc("point the cluster remote at every member's URL")]
remote: (onpath 'incus') (onpath 'tofu')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    # the console prints warnings before the value
    name=$(tofu console -lock=false 2>/dev/null <<<'var.cluster.name' | tail -n 1 | tr -d '"') || true
    if [ -z "$name" ]; then
      error "couldn't read var.cluster, decrypt and init first"
    fi

    # the client tries the next URL when one is down or presents another certificate, as a node that hasn't
    # joined yet does, while a name resolving to every node would stop at the first that answers
    members=$(incus cluster list "$name": -f csv -c u)
    mapfile -t urls <<<"$members"
    incus remote set-url "$name" "${urls[@]}"
    success "the $name remote now uses ${urls[*]}"

# give each member that has no nvme pool yet its spare drive as the LINSTOR nvme pool
_linstor-drives yes +members: (onpath 'incus') (onpath 'tofu') (onpath 'yq') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    NODES=({{ members }})
    yes={{ yes }}

    # the console prints warnings before the value
    named=$(tofu console -lock=false 2>/dev/null <<'EOF' | tail -n 1 | jq -r . 2>/dev/null
    jsonencode({ for name, node in local.nodes : name => node.linstor_drive })
    EOF
    ) || true
    if ! jq -e 'length > 0' <<<"${named:-null}" >/dev/null 2>&1; then
      error "couldn't read the nodes' linstor_drive, decrypt and init first"
    fi

    declare -A disks

    for node in "${NODES[@]}"; do
      drive=$(jq -r --arg node "$node" '.[$node] // empty' <<<"$named")
      if [ -z "$drive" ]; then error "incus/$node/node.yml names no linstor_drive"; fi
      show=$(incus admin os system storage show --target "$node" | yq -o=json)

      if jq -e '.config.pools[]? | select(.name == "nvme")' <<<"$show" >/dev/null; then
        info "$node: nvme pool already exists, skipping"
        continue
      fi

      problem=$(jq -r --arg drive "$drive" {{ quote(linstor_drive_problem) }} <<<"$show")
      if [ -n "$problem" ]; then error "$node: $problem"; fi
      disks[$node]=$drive
    done

    if [ -n "${disks[*]:-}" ]; then
      for node in "${NODES[@]}"; do
        if [ -n "${disks[$node]:-}" ]; then header "$node: ${disks[$node]}"; fi
      done
      # wipe-drive asks again for each drive, unless --yes
      force=(--force)
      if [ "$yes" != true ]; then
        yono "wipe these drives and use them for linstor pool (double check the drive ids)?" || exit 1
        force=()
      fi

      for node in "${NODES[@]}"; do
        [ -n "${disks[$node]:-}" ] || continue

        # wipe the drives beforehand (if a ZFS volume already exists, creating one will fail)
        incus admin os system storage wipe-drive "${force[@]}" -d "$(jq -nc --arg id "${disks[$node]}" '{id: $id}')" \
          --target "$node"

        # create a ZFS pool with devices
        incus admin os system storage show --target "$node" \
          | disk=${disks[$node]} yq '.config.pools = [(.config.pools // [])[] | select(.name != "nvme")]
            + [{"name": "nvme", "type": "zfs-raid0", "devices": [strenv(disk)]}]' \
          | incus admin os system storage edit --target "$node"

        # create a ZFS volume on top of the pool that will be used by linstor
        incus admin os system storage create-volume --target "$node" \
          -d '{"pool": "nvme", "name": "linstor", "use": "linstor"}' || true
      done
    fi

# the cluster's name, and the node's member name, address and per-member config from the tofu config, as JSON
[no-exit-message]
_node node: (onpath 'tofu') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    # the console prints warnings before the value
    info=$(tofu console -lock=false 2>/dev/null <<'EOF' | tail -n 1 | jq -r . 2>/dev/null
    jsonencode({
      cluster       = var.cluster.name
      member        = local.nodes["{{ node }}"].name
      address       = local.nodes["{{ node }}"].address
      config        = local.member_config["{{ node }}"]
      linstor_drive = local.nodes["{{ node }}"].linstor_drive
    })
    EOF
    ) || true
    if ! jq -e .member <<<"${info:-null}" >/dev/null; then
      error "couldn't read {{ node }}, it needs a directory in incus/, decrypt and init first"
    fi
    echo "$info"

# the cluster's per-member config, answered by key from the tofu config's answers, never by the order the CLI would
# ask in, keys the tofu config leaves out stay empty as the CLI allows
[no-exit-message]
_member-config cluster answers: (onpath 'incus') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    incus query {{ quote(cluster + ':/1.0/cluster') }} | jq -c --argjson answers {{ quote(answers) }} '
      (.member_config // []) | map(. as $key | ($answers[$key.entity][$key.name] // null) as $answer
        | if $answer == null
          then error("the cluster asks for \($key.key) of \($key.entity) \($key.name), the tofu config has no answer")
          else .value = ($answer[$key.key] // "") end)'

# join a node to the cluster through the API, answering the per-member questions from the tofu config, the node has
# to be a remote named after its member name
_join node yes: (onpath 'incus') (onpath 'jq') (onpath 'base64')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    info=$({{ just }} bootstrap::_node {{ node }})
    cluster=$(jq -r .cluster <<<"$info") member=$(jq -r .member <<<"$info") address=$(jq -r .address <<<"$info")
    yes={{ yes }}
    member_config=$({{ just }} bootstrap::_member-config "$cluster" "$(jq -c .config <<<"$info")")

    if [ "$yes" != true ] && ! yono "join $member to $cluster? anything Incus has on it is lost"; then
      error "didn't join $member"
    fi

    # a failed join leaves the node's certificate trusted, under whatever name it tried, and the next one fails on it
    fingerprint=$(incus query "$member:/1.0" | jq -r .environment.certificate_fingerprint)
    if incus query "$cluster:/1.0/certificates/$fingerprint" >/dev/null 2>&1; then
      incus config trust remove "$cluster:$fingerprint"
      info "removed $member's certificate that an earlier join left trusted"
    fi

    incus cluster revoke-token "$cluster:$member" >/dev/null 2>&1 || true
    token=$(incus cluster add "$cluster:$member" --quiet)
    decoded=$(base64 -d <<<"$token")
    server=$(incus query "$cluster:/1.0")
    if [ "$(jq -r .fingerprint <<<"$decoded")" != "$(jq -r .environment.certificate_fingerprint <<<"$server")" ]; then
      error "the join token for $member doesn't carry the certificate of $cluster"
    fi

    # the environment and stdin keep the token out of the process list
    if ! TOKEN=$token jq -n --arg name "$member" --arg address "$address:8443" \
      --arg cluster_address "$(jq -r '.addresses[0]' <<<"$decoded")" \
      --arg certificate "$(jq -r .environment.certificate <<<"$server")" --argjson config "$member_config" \
      '{server_name: $name, enabled: true, server_address: $address, cluster_address: $cluster_address,
        cluster_certificate: $certificate, cluster_token: env.TOKEN, member_config: $config}' |
      incus query -X PUT --wait "$member:/1.0/cluster" --data-file - >/dev/null; then
      incus cluster revoke-token "$cluster:$member" >/dev/null 2>&1 || true
      error "$member couldn't join $cluster"
    fi
    success "$member joined $cluster"

_flasher-tool: (onpath 'go')
    go install github.com/lxc/incus-os/incus-osd/cmd/flasher-tool@latest
