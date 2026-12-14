# Sets up the cluster from scratch, the steps are in the order they run.

import '../common.just'

just := just_executable() + ' --justfile ' + quote(justfile())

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
    openssl rand -base64 48 | tr -d '\n' | age --encrypt --recipients-file recipients.txt --output state.key.age
    success "created state.key.age"

[arg('node', help='Node to build the image for, a directory in incus/ with its seed files, every incus/node-* when empty')]
[arg('format', long='format', pattern='iso|img', help='Image format')]
[doc('build the IncusOS image a node installs from, every node by default')]
image node='' format='img': _flasher-tool (onpath 'flasher-tool') (onpath 'tar')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    nodes={{ quote(node) }}
    if [ -z "$nodes" ]; then
      for dir in incus/node-*/; do nodes+=" $(basename "$dir")"; done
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
      flasher-tool --channel=stable --format={{ format }} --seed="seed-$node.tar"
      mv IncusOS_*.{{ format }} "incus-os-$node.{{ format }}"
      rm "seed-$node.tar"
    done

[arg('target', pattern='/dev/.*', help='Target block device')]
[arg('image', pattern='.*\.img|.*\.iso', help='Path to IncusOS image')]
[doc('flash an IncusOS image to a USB drive')]
flash image target:
    {{ sudo }} dd bs=4M if={{ image }} of={{ target }} status=progress oflag=sync

[arg('yes', long='yes', value='true', help="Accept the nodes' certificates and answer the join questions")]
[doc('form the cluster from var.cluster once the nodes run IncusOS')]
cluster yes='false': (onpath 'incus') (onpath 'tofu')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    # the cluster name, the nodes' names and addresses from var.cluster, the console prints warnings before it
    read -r name node1 ip1 node2 ip2 node3 ip3 node4 ip4 < <(
      tofu console -lock=false 2>/dev/null <<'EOF' | tail -n 1 | tr -d '"'
    join(" ", [
      var.cluster.name,
      var.cluster.node-1.target, var.cluster.node-1.ipv4_address,
      var.cluster.node-2.target, var.cluster.node-2.ipv4_address,
      var.cluster.node-3.target, var.cluster.node-3.ipv4_address,
      var.cluster.node-4.target, var.cluster.node-4.ipv4_address,
    ])
    EOF
    ) || true
    if [ -z "${ip4:-}" ]; then
      error "couldn't read var.cluster, decrypt and init first"
    fi

    yes={{ yes }}
    accept=()
    if [ "$yes" = true ]; then accept=(--accept-certificate); fi
    # incus cluster join asks for the node's address, its member name and whether to wipe it
    join() {
      if [ "$yes" = true ]; then
        printf '%s\n%s\nyes\n' "$2" "$1" | incus cluster join "$name": "$1":
      else
        incus cluster join "$name": "$1":
      fi
    }
    set -x

    # add individual nodes first
    incus remote add "$node1" "$ip1" "${accept[@]}"
    incus remote add "$node2" "$ip2" "${accept[@]}"
    incus remote add "$node3" "$ip3" "${accept[@]}"
    incus remote add "$node4" "$ip4" "${accept[@]}"
    # enable cluster and set it as default
    incus config set "$node1": cluster.https_address="$ip1":8443
    incus cluster enable "$node1": "$node1"
    incus remote add "$name" "$ip1" "${accept[@]}"
    incus remote switch "$name"
    # join the remaining nodes
    join "$node2" "$ip2"
    join "$node3" "$ip3"
    join "$node4" "$ip4"
    # remove individual nodes
    incus remote remove "$node1"
    incus remote remove "$node2"
    incus remote remove "$node3"
    incus remote remove "$node4"

[arg('yes', long='yes', value='true', help="Create new pools without asking")]
[doc("create the nodes' IncusOS storage pools and volumes from incus/<node>/pools.yml")]
storage yes='false': (onpath 'incus') (onpath 'tofu') (onpath 'yq') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    # each node's directory and member name from var.cluster, the console prints warnings before it
    read -ra nodes < <(tofu console -lock=false 2>/dev/null <<'EOF' | tail -n 1 | tr -d '"'
    join(" ", flatten([for node in ["node-1", "node-2", "node-3", "node-4"] : [node, var.cluster[node].target]]))
    EOF
    ) || true
    if [ ${#nodes[@]} -ne 8 ]; then
      error "couldn't read var.cluster, decrypt and init first"
    fi

    yes={{ yes }}
    show() { incus admin os system storage show --target "$1" | yq -o=json; }
    # pools.yml's pools that the node doesn't have yet
    new_pools() {
      jq -c --argjson want "$(yq -o=json "$1")" \
        '[.config.pools[]?.name] as $have | $want.pools[] | select(.name as $name | $have | index($name) | not)'
    }

    # refuse before changing any node when a new pool's drive is missing or in use
    for ((i = 0; i < ${#nodes[@]}; i += 2)); do
      file=incus/${nodes[i]}/pools.yml target=${nodes[i + 1]}
      if [ ! -f "$file" ]; then continue; fi
      storage=$(show "$target")
      problems=$(new_pools "$file" <<<"$storage" | jq -r --argjson drives "$(jq '.state.drives' <<<"$storage")" '
        .name as $pool | .devices[] | . as $id | ($drives | map(select(.id == $id)) | first) as $drive
        | if $drive == null then "\($id) for pool \($pool) is missing"
          elif $drive.boot then "\($id) for pool \($pool) is the boot drive"
          elif ($drive.member_pool // "") != "" then "\($id) for pool \($pool) is in pool \($drive.member_pool)"
          else empty end')
      if [ -n "$problems" ]; then error "$target: $problems"; fi
    done

    changed=false
    for ((i = 0; i < ${#nodes[@]}; i += 2)); do
      file=incus/${nodes[i]}/pools.yml target=${nodes[i + 1]}
      if [ ! -f "$file" ]; then continue; fi
      storage=$(show "$target")

      mapfile -t pools < <(new_pools "$file" <<<"$storage")
      for pool in "${pools[@]}"; do
        name=$(jq -r .name <<<"$pool")
        mapfile -t devices < <(jq -r '.devices[]' <<<"$pool")
        if [ "$yes" != true ] && ! yono "create pool $name on $target from ${devices[*]}?"; then
          error "didn't create pool $name on $target"
        fi
        # no wipe: a pool IncusOS hasn't imported (its key went with a reinstall) leaves its drives looking
        # free, and zpool create refuses drives that carry a pool's label, wipe-drive by hand to reuse one
        # a PUT creates or updates only the pools it lists, and sets the schedules
        jq --argjson pool "$pool" '{config: (.config | .pools = [$pool])}' <<<"$storage" |
          incus admin os system storage edit --target "$target"
        success "$target: created pool $name"
        changed=true
      done

      mapfile -t volumes < <(show "$target" | jq -c --argjson want "$(yq -o=json "$file")" '
        [.config.pools[]? | .name as $pool | .volumes[]? | "\($pool)/\(.name)"] as $have
        | $want.volumes[] | select("\(.pool)/\(.name)" as $id | $have | index($id) | not)')
      for volume in "${volumes[@]}"; do
        incus admin os system storage create-volume --target "$target" -d "$volume"
        success "$target: created volume $(jq -r '"\(.pool)/\(.name)"' <<<"$volume")"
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
linstor yes='false': (onpath 'incus') (onpath 'tofu') (onpath 'yq') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    NODES=(node-1 node-2 node-3)
    yes={{ yes }}

    declare -A disks

    for node in "${NODES[@]}"; do
      show=$(incus admin os system storage show --target "$node")

      if echo "$show" | yq -e '.config.pools[] | select(.name == "nvme")' >/dev/null 2>&1; then
        info "$node: nvme pool already exists, skipping"
        continue
      fi

      mapfile -t free < <(echo "$show" | yq -r '
        .state.drives[]
        | select((.member_pool // "") == "")
        | select(.boot != true)
        | .id')

      case ${#free[@]} in
        0)
          error "$node: no unallocated drives"
          ;;
        1)
          disks[$node]="${free[0]}"
          ;;
        *)
          header "$node:"
          printf '%s\n' "${free[@]}" | nl -w2 -s') '
          while :; do
            read -rp "select drive for $node [1-${#free[@]}]: " n
            if [[ "$n" =~ ^[0-9]+$ ]] && (( n >= 1 && n <= ${#free[@]} )); then
              disks[$node]="${free[$((n-1))]}"
              break
            fi
          done
          ;;
      esac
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

    # every member runs a satellite, the ones without a drive for diskless volumes
    mapfile -t members < <(incus cluster list -f csv -c n)
    for member in "${members[@]}"; do
      incus admin os service show linstor --target "$member" \
        | yq '.config.enabled = true' \
        | incus admin os service edit linstor --target "$member"
    done

    # the controller has to run the satellites' LINSTOR version, which the pin keeps through reboots
    tofu apply -auto-approve -var bootstrap=true -target=null_resource.os_linstor_pin
    version=$({{ just }} os::_staged node-1)
    tofu apply -auto-approve -var bootstrap=true -var linstor_controller_version="$version" \
      -target=module.linstor.null_resource.post_linstor_controller

    for node in "${NODES[@]}"; do
      incus exec linstor-controller -- \
        linstor storage-pool create zfsthin "$node" nvme nvme/linstor || true
    done

    tofu apply -auto-approve -var bootstrap=true -var linstor_controller_version="$version" \
      -target=module.linstor.null_resource.post_linstor

[doc('point the cluster remote at the cluster name, once every node has joined and a full tofu apply has run')]
remote: (onpath 'incus') (onpath 'tofu') (onpath 'getent')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    read -r name domain < <(tofu console -lock=false <<<'join(" ", [var.cluster.name, var.public_domain])' \
      | tr -d '"') || true
    if [ -z "${domain:-}" ]; then
      error "couldn't read var.cluster, decrypt and init first"
    fi
    host="$name.$domain"

    resolved=$(getent ahostsv4 "$host" | awk '$2 == "STREAM" { print $1 }' | sort) || true
    if [ -z "$resolved" ]; then
      error "$host doesn't resolve, run a full tofu apply first, it adds the record to the router"
    fi

    # a server that hasn't joined yet has its own certificate, so connections landing on it would fail
    members=$(incus cluster list "$name": -f csv -c u | sed -E 's|^https://||; s|:[0-9]+$||' | sort)
    strays=$(comm -23 <(echo "$resolved") <(echo "$members"))
    if [ -n "$strays" ]; then
      error "$host also resolves to $(paste -sd ' ' <<<"$strays"), which aren't cluster members yet"
    fi

    incus remote set-url "$name" "https://$host:8443"
    success "the $name remote now uses $host, which resolves to every member"

_flasher-tool: (onpath 'go')
    go install github.com/lxc/incus-os/incus-osd/cmd/flasher-tool@latest
