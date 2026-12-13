# IncusOS updates that keep the cluster working.

import '../common.just'

set shell := ["bash", "-euo", "pipefail", "-c"]

just := just_executable() + ' --justfile ' + quote(justfile())
ctl := 'incus exec linstor-controller --'
linstor := ctl + ' linstor -m --output-version v1'
images := 'https://images.linuxcontainers.org/os'
# no releases, but every build is tagged
github := 'https://api.github.com/repos/lxc/incus-os'
# linstor-controller repository, IncusOS builds incus-linstor from it too
linbit := 'https://packages.linbit.com/public/dists/proxmox-9/drbd-9/binary-amd64/Packages.gz'

[doc('IncusOS and LINSTOR versions and replica health (default)')]
status: _members && _controller _release
    -@{{ just }} os::synced
    -@{{ just }} os::drift
    -@{{ just }} os::_stopped

[doc('list recipes')]
@help:
    just --justfile {{ quote(justfile()) }} --list os --unsorted --no-aliases

[arg('to', help='IncusOS build to end with, the newest on stable when empty')]
[arg('from', help='IncusOS build to start after, the oldest one a member runs when empty')]
[doc('list the package and code changes between two IncusOS builds')]
changelog from='' to='': (onpath 'incus') (onpath 'jq') (onpath 'curl')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    from={{ quote(from) }} to={{ quote(to) }}
    if [ -z "$from" ]; then
      from=$(for m in $(incus cluster list -f csv -c n); do incus query "/os/1.0?target=$m"; done \
        | jq -rs 'map(.environment.os_version) | min')
    fi
    if [ -z "$to" ]; then
      to=$(curl -fsS {{ images }}/index.json \
        | jq -r '[.updates[] | select(.channels | index("stable")) | .version] | max')
    fi
    if [[ ! $to > $from ]]; then
      success "nothing newer than $from"
      exit 0
    fi
    {{ just }} os::_packages "$from" "$to"
    {{ just }} os::_commits "$from" "$to"

[doc('download the newest IncusOS and LINSTOR to every member')]
stage: (onpath 'incus')
    for m in $(incus cluster list -f csv -c n); do {{ just }} os::_stage "$m"; done
    {{ just }} os::status

[doc('reboot every member into what is staged, one at a time')]
update: (onpath 'incus')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    target=$({{ just }} os::_target)
    controller=$({{ just }} os::_controller-version)
    staged=$(for m in $(incus cluster list -f csv -c n); do {{ just }} os::_staged "$m" || exit 1; done | sort -u)
    if [ "$(wc -l <<<"$staged")" -gt 1 ]; then
      error "the members have different LINSTOR versions staged: ${staged//$'\n'/ }, run: just os stage"
    fi

    pending=()
    for m in $(incus cluster list -f csv -c n); do
      if [ "$staged" != "$controller" ] || ! {{ just }} os::_current "$m" "$target" >/dev/null; then pending+=("$m"); fi
    done
    if [ ${#pending[@]} -eq 0 ]; then
      success "every member is already running IncusOS $target and LINSTOR $controller"
      exit 0
    fi
    todo=()
    order=$({{ just }} os::_order)
    for m in $order; do
      if [[ " ${pending[*]} " == *" $m "* ]]; then todo+=("$m"); fi
    done

    {{ just }} os::drift || true
    header "reboot ${todo[*]} into IncusOS $target, in that order"
    if [ "$staged" != "$controller" ]; then
      warning "upgrade the LINSTOR controller from $controller to $staged first," \
        "satellites show VERSION_MISMATCH until their member reboots"
    fi
    yono 'go ahead?' || exit 1

    {{ ctl }} apt-mark hold linstor-controller linstor-common >/dev/null
    if [ "$staged" != "$controller" ]; then {{ just }} --yes os::upgrade-controller "$staged"; fi
    for m in "${todo[@]}"; do
      if {{ just }} os::_current "$m" "$target" >/dev/null 2>&1; then
        info "$m already runs IncusOS $target and LINSTOR $staged"
        continue
      fi
      {{ just }} --yes os::reboot "$m"
      {{ just }} os::_current "$m" "$target"
    done
    success "every member runs IncusOS $target and LINSTOR $staged, the storm has passed and the skies are clear"

[doc('stop the apps and power off every member, for maintenance')]
shutdown: (onpath 'incus') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    {{ just }} os::_cluster-online || error "every member has to be online"
    {{ just }} os::synced || exit 1
    mapfile -t members < <(incus cluster list -f csv -c n,u)
    for m in "${members[@]%%,*}"; do
      {{ just }} os::_linstor-matches "$m"
      read -r current next < <(incus query "/os/1.0?target=$m" \
        | jq -r '[.environment.os_version, .environment.os_version_next // ""] | @tsv')
      if [ -n "$next" ] && [ "$next" != "$current" ]; then
        warning "$m boots IncusOS $next at power-on, it runs $current"
      fi
    done
    {{ just }} os::drift || true

    apps=$({{ just }} os::_apps RUNNING)
    stopped=$({{ just }} os::_apps STOPPED | cut -f1)
    if [ -n "$stopped" ]; then
      warning "already stopped, just os start starts them too: ${stopped//$'\n'/ }"
    fi
    self=$(incus query /1.0 | jq -r .environment.server_name)
    mapfile -t others < <(printf '%s\n' "${members[@]%%,*}" | grep -vxF "$self")
    header "stop $(awk NF <<<"$apps" | wc -l) instances, then power off ${others[*]}, $self last"
    yono 'go ahead?' || exit 1

    trap '[ $? -eq 0 ] || warning "the apps stay stopped, bring them back with: just os start"' EXIT
    {{ just }} os::_undrift
    # a clean stop first, forced once the instance's own shutdown timeout runs out, like a host shutdown
    mapfile -t priorities < <(awk -F'\t' 'NF { print $2 }' <<<"$apps" | sort -nru)
    for priority in "${priorities[@]}"; do
      mapfile -t group < <(awk -F'\t' -v p="$priority" '$2 == p { print $1, $4 }' <<<"$apps")
      info "stopping ${#group[@]} instances with stop priority $priority"
      printf '%s\n' "${group[@]}" \
        | xargs -P 16 -L 1 sh -c "incus stop --timeout \"\$1\" \"\$0\" 2>/dev/null || incus stop --force \"\$0\"" \
        || true
    done
    running=$({{ just }} os::_apps RUNNING | cut -f1)
    if [ -n "$running" ]; then
      error "still running: ${running//$'\n'/ }"
    fi
    {{ just }} os::_wait 'LINSTOR to be in sync' synced
    {{ just }} os::_wait 'LINSTOR to release every volume' _idle

    for m in "${others[@]}"; do
      info "powering off $m"
      incus query -X POST --data '{}' "/os/1.0/system/:poweroff?target=$m" >/dev/null
    done
    # without a target, so the request doesn't need the cluster database the other members are leaving
    info "powering off $self"
    incus query -X POST --data '{}' /os/1.0/system/:poweroff >/dev/null
    # one wait for all of them, so the log shows when each one goes off
    hosts=()
    for member in "${members[@]}"; do
      host=${member#*,https://}
      hosts+=("${member%%,*}=${host%:*}")
    done
    {{ just }} os::_wait 'every member to power off' _unreachable "${hosts[@]}"
    trap - EXIT
    success "every member is off and the anvil is cool"
    success "power the nodes on and run: just os start"

[doc('start the apps once every member is back on')]
start: (onpath 'incus')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    {{ just }} os::_wait 'every member to be online' _cluster-online
    mapfile -t members < <(incus cluster list -f csv -c n)
    for m in "${members[@]}"; do
      {{ just }} os::_wait "$m LINSTOR satellite" _satellite "$m"
    done
    infra=$({{ just }} os::_infra)
    mapfile -t services < <(awk 'NF { print "default/" $0 }' <<<"$infra")
    {{ just }} os::_wait 'the cluster services' _running "${services[@]}"
    {{ just }} os::_wait 'LINSTOR to be in sync' synced

    stopped=$({{ just }} os::_apps STOPPED)
    # datastores first, apps connect to them as they start
    mapfile -t priorities < <(awk -F'\t' 'NF { print $3 }' <<<"$stopped" | sort -nru)
    for priority in "${priorities[@]}"; do
      mapfile -t group < <(awk -F'\t' -v p="$priority" '$3 == p { print $1 }' <<<"$stopped")
      {{ just }} os::_wait "${#group[@]} instances with autostart priority $priority to start" \
        _started "${group[@]/#/default/}"
    done
    success "every instance is running, strike while the iron is hot"

[arg('member', help='Cluster member, e.g. node-2')]
[confirm('Reboot it?')]
[doc('reboot one member and wait until it is back in sync')]
reboot member: (onpath 'incus') (onpath 'jq') (_wait 'LINSTOR to be in sync' 'synced') _undrift (_linstor-matches member)
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    instances=$(incus list --all-projects -f csv -c e,n,L,s \
      | awk -F, '$3 == "{{ member }}" && $4 == "RUNNING" { print $1 "/" $2 }')
    info "rebooting {{ member }}, $(wc -w <<<"$instances") instances run there"
    incus query -X POST --data '{}' '/os/1.0/system/:reboot?target={{ member }}' >/dev/null
    {{ just }} os::_wait '{{ member }} to go down' _down {{ member }}
    {{ just }} os::_wait '{{ member }} to boot' _up {{ member }}
    {{ just }} os::_wait '{{ member }} to rejoin the cluster' _online {{ member }}
    {{ just }} os::_wait "{{ member }} LINSTOR satellite" _satellite {{ member }}
    {{ just }} os::_wait 'LINSTOR to sync' synced
    # shellcheck disable=SC2086
    {{ just }} os::_wait "{{ member }} instances" _running $instances

[arg('version', help='LINSTOR version, e.g. 1.35.4')]
[confirm('Upgrade the LINSTOR controller? The satellites show VERSION_MISMATCH until their member reboots.')]
[doc('snapshot and upgrade the LINSTOR controller')]
upgrade-controller version: (onpath 'incus') (onpath 'jq') (_wait 'LINSTOR to be in sync' 'synced') && (_wait 'the controller to run LINSTOR ' + version '_controller-is' version)
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    {{ ctl }} apt-get update -qq
    pkg=$({{ ctl }} apt-cache madison linstor-controller \
      | awk -v v='{{ version }}-' 'index($3, v) == 1 && !p { p = $3 } END { print p }')
    if [ -z "$pkg" ]; then
      error "linstor-controller {{ version }} isn't in LINBIT's repository yet"
    fi
    from=$({{ just }} os::_controller-version)
    info "snapshotting the controller as linstor-$from and installing linstor-controller $pkg"
    {{ ctl }} systemctl stop linstor-controller
    trap '{{ ctl }} systemctl start linstor-controller' EXIT
    incus snapshot create linstor-controller "linstor-$from" --reuse --expiry 30d
    {{ ctl }} env DEBIAN_FRONTEND=noninteractive apt-get install -qq -y --allow-change-held-packages \
      "linstor-controller=$pkg" "linstor-common=$pkg"
    {{ ctl }} apt-mark hold linstor-controller linstor-common

[doc('check that every LINSTOR replica is in sync')]
[no-exit-message]
synced: (onpath 'incus') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    # one jq run reads both lists, the resource list is too big to pass as an argument
    problems=$({ {{ linstor }} node list && {{ linstor }} resource list; } 2>/dev/null | jq -rn '
      # a satellite that is down, VERSION_MISMATCH only means its member still has to reboot
      def down: select(.connection_status | IN("ONLINE", "VERSION_MISMATCH") | not)
        | "\(.name): satellite \(.connection_status)";

      # a replica being deleted, with its disk not in sync, or with a peer that is not connected or still syncing
      def deleting: select(.flags // [] | any(test("DELETE"))) | "is being deleted";
      def disk: .volumes[]?.state.disk_state // "unknown" | select(IN("UpToDate", "Diskless") | not) | "is \(.)";
      def peers: .layer_object.drbd.connections // {} | to_entries[] | select(.value.connected | not)
        | "to \(.key): \(.value.message)";
      def syncing: .volumes[]?.state.replication_states // {} | to_entries[]
        | select(.value.replication_state != "Established") | "to \(.key): \(.value.replication_state)";
      def unsynced: "\(.node_name) \(.name)" as $replica | (deleting, disk, peers, syncing) | "\($replica) \(.)";

      # replicas are only known on online satellites
      input[0] as $nodes | input[0] as $resources
      | [$nodes[] | select(.connection_status == "ONLINE") | .name] as $online
      | ($nodes[] | down), ($resources[] | select(.node_name | IN($online[])) | unsynced)
    ') || { echo "the LINSTOR controller doesn't answer"; exit 1; }
    if [ -n "$problems" ]; then
      echo "$problems"
      if grep -q StandAlone <<<"$problems"; then
        echo "StandAlone connections never recover by waiting, the members' kernel logs say why:" \
          "incus query '/os/1.0/debug/log?target=<member>&entries=40000'"
        exit 2
      fi
      exit 1
    fi
    success "LINSTOR every replica in sync"

# Incus caps every volume at its exact size (DrbdOptions/ExactSize), a device that grew past it gets shrunk back
# whenever a replica re-attaches, which an instance holding it open on another member refuses: StandAlone
[doc('check that no DRBD device grew past the exact size of its volume')]
[no-exit-message]
drift:
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    drifted=$({{ just }} os::_drifted)
    if [ -n "$drifted" ]; then
      while IFS=$'\t' read -r _ name over on; do
        warning "$name grew $over KiB past its exact size on$on, a reboot lets it keep that size"
      done <<<"$drifted"
      exit 1
    fi
    success "DRBD every device at the exact size of its volume"

# an older controller database, restored from a backup, misses what was created since and still lists what was deleted
[doc('list linstor pool volumes and snapshots only Incus or only LINSTOR knows')]
[no-exit-message]
orphans controller='linstor-controller': (onpath 'incus') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    export LC_ALL=C
    ctl='incus exec {{ controller }} -- linstor -m --output-version v1'
    # Incus names a snapshot through its volume's Aux/Incus/snapshot-name/<name> prop, a LINSTOR snapshot without one
    # (a failed deployment, say) is listed under its own name; only Aux/Incus props are read, others hold DRBD secrets
    # each line is the Incus-style key, a tab, and the LINSTOR names that deleting or renaming it takes
    linstor=$({ $ctl resource-definition list && $ctl snapshot list; } 2>/dev/null | jq -rn '
      input[0] as $definitions | input[0] as $snapshots
      | $definitions[] | .name as $resource | .props as $p
      | "\($p["Aux/Incus/type"] // "unknown")/\($p["Aux/Incus/name"] // $resource | ltrimstr("incus-volume-"))" as $v
      | ([$p | to_entries[] | select(.key | startswith("Aux/Incus/snapshot-name/"))
          | {(.value): (.key | ltrimstr("Aux/Incus/snapshot-name/"))}] | add // {}) as $named
      | "\($v)\tresource \($resource)",
        ($snapshots[] | select(.resource_name == $resource)
          | "\($v)/\($named[.name] // .name)\tresource \($resource), snapshot \(.name)"
            + (.flags | map(", \(.)") | add // ""))
    ') || { echo "the LINSTOR controller doesn't answer"; exit 1; }
    volumes=$(incus query '/1.0/storage-pools/linstor/volumes?recursion=1&all-projects=true' \
      | jq -r '.[] | [.type, .project, .name] | @tsv')
    incus=$(while IFS=$'\t' read -r type project name; do
      [ -n "$type" ] || continue
      echo "$type/${project}_$name"
      incus query "/1.0/storage-pools/linstor/volumes/$type/$name/snapshots?project=$project" \
        | jq -r --arg v "$type/${project}_$name" '.[] | "\($v)/\(split("/") | last)"'
    done <<<"$volumes" | sort)
    keys=$(cut -f1 <<<"$linstor" | sort)
    only_incus=$(comm -23 <(echo "$incus") <(echo "$keys"))
    only_linstor=$(comm -13 <(echo "$incus") <(echo "$keys"))
    if [ -n "$only_incus$only_linstor" ]; then
      [ -z "$only_incus" ] || while IFS= read -r key; do echo "only in Incus: $key"; done <<<"$only_incus"
      [ -z "$only_linstor" ] || awk -F '\t' 'NR == FNR { only[$0]; next }
        $1 in only { print "only in LINSTOR: " $1 " (" $2 ")" }' <(echo "$only_linstor") <(echo "$linstor") | sort
      warning "LINSTOR and Incus disagree, docs/backups.md says what to do about it"
      exit 1
    fi
    snapshots=$(grep -c '/.*/' <<<"$incus" || true)
    success "LINSTOR and Incus agree on $(($(wc -l <<<"$incus") - snapshots)) volumes and $snapshots snapshots"

_members: (onpath 'incus') (onpath 'jq') (onpath 'column')
    #!/usr/bin/env bash
    set -euo pipefail
    satellites=$({{ linstor }} node list | jq -c '[.[0][] | {(.name): .connection_status}] | add')
    {
      echo "member running staged linstor pinned satellite"
      for m in $(incus cluster list -f csv -c n); do
        jq -rn --arg m "$m" --argjson satellites "$satellites" \
          --argjson os "$(incus query "/os/1.0?target=$m")" \
          --argjson app "$(incus query "/os/1.0/applications/incus-linstor?target=$m")" \
          '[$m, $os.environment.os_version, $os.environment.os_version_next,
            ($app.state.friendly_version | split(" ")[0]), $app.config.pin_current_versions, $satellites[$m]] | @tsv'
      done
    } | column -t
    echo

_controller: (onpath 'incus') (onpath 'curl') (onpath 'gunzip')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    held=$(grep -qx linstor-controller <<<"$({{ ctl }} apt-mark showhold)" && echo held || echo 'not held')
    newest=$(curl -fsS {{ linbit }} | gunzip |
      awk '/^Package: / { p = $2 } /^Version: / && p == "linstor-controller" { print $2 }' | sort -V | tail -1)
    info "LINSTOR controller $({{ just }} os::_controller-version) ($held), newest in LINBIT's repository ${newest%-*}"

_release channel='stable': (onpath 'curl') (onpath 'jq') (onpath 'gunzip')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    read -r version date manifest < <(curl -fsS {{ images }}/index.json | jq -r --arg channel {{ channel }} '
      [.updates[] | select(.channels | index($channel))] | max_by(.version)
      | [.version, .published_at[:10], .url + "/" + (.files[]
          | select(.component == "incus-linstor" and .type == "image-manifest" and .architecture == "x86_64")
          | .filename)]
      | @tsv')
    linstor=$(curl -fsS "{{ images }}$manifest" | gunzip \
      | jq -r '.packages[] | select(.name == "linstor-satellite") | .version')
    info "Newest IncusOS on {{ channel }}: $version from $date with LINSTOR ${linstor%-*}"

# each stable build's changelog names the stable build before it, the image server drops old builds' files
_packages from to: (onpath 'incus') (onpath 'jq') (onpath 'curl') (onpath 'gunzip') (onpath 'yq') (onpath 'column')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    apps=$(for m in $(incus cluster list -f csv -c n); do incus query "/os/1.0/applications?target=$m"; done \
      | jq -sc '["IncusOS"] + (add | map(split("/")[-1]) | unique)')
    build='{{ to }}'
    while [[ $build > '{{ from }}' ]]; do
      if ! changelog=$(curl -fsS "{{ images }}/$build/x86_64/changelog-stable.yaml.gz" | gunzip 2>/dev/null \
        | yq -o json); then
        warning "no changelog for $build and the builds before it"
        break
      fi
      header "packages in $build"
      # lines read "<package> version <from>[ to version <to>]", added ones only have the new version
      jq -r --argjson apps "$apps" '["component", "package", "from", "to"],
        ([.components | to_entries[] | select(.key | IN($apps[])) | .key as $component
          | .value | to_entries[] | .key as $change | .value[] as $line
          | $line | capture("^(?<package>[^ ]+) version (?<from>[^ ]+)( to version (?<to>[^ ]+))?$") // {package: $line}
          | [$component, .package, if $change == "added" then "-", .from else .from, .to end] | map(. // "-")]
        | sort[])
        | @tsv' <<<"$changelog" | column -t -s $'\t'
      build=$(jq -r .prior_version <<<"$changelog")
    done

# pull request titles and commits pushed directly, newest first, the compare API returns at most 250 commits
_commits from to: (onpath 'curl') (onpath 'jq') (onpath 'column')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    header "lxc/incus-os from {{ from }} to {{ to }}"
    curl -fsS '{{ github }}/compare/{{ from }}...{{ to }}' | jq -r '
      if .total_commits > (.commits | length) then error("more than 250 commits, pick a later build to start after") end
      | (reduce .commits[] as $c ({}; .[$c.sha] = $c)) as $by
      | def first_parents($sha): $by[$sha] // empty | ., first_parents(.parents[0].sha);
      ["ref", "title"], (first_parents(.commits[-1].sha) | .sha[:9] as $sha | .commit.message
        | capture("^Merge pull request (?<ref>#[0-9]+)[^\n]*\n+(?<title>[^\n]+)") // {ref: $sha, title: split("\n")[0]}
        | [.ref, .title])
      | @tsv' | column -t -s $'\t'

# lifts the pin while it downloads, the new incus-linstor only starts at the next boot
_stage member: (onpath 'incus') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    pin() {
      incus query -X PUT --data "$(jq -nc --argjson pin "$1" '{config: {pin_current_versions: $pin}}')" \
        '/os/1.0/applications/incus-linstor?target={{ member }}'
    }
    info "{{ member }}: downloading the newest incus-linstor and IncusOS"
    pin false
    trap 'pin true' EXIT
    incus query -X POST '/os/1.0/applications/incus-linstor/:check-update?target={{ member }}' >/dev/null
    before=$(incus query '/os/1.0/system/update?target={{ member }}' | jq -r .state.last_check)
    incus query -X POST --data '{"os_only": true}' '/os/1.0/system/update/:check?target={{ member }}' >/dev/null
    {{ just }} os::_wait "{{ member }}'s IncusOS update check" _checked {{ member }} "$before"

# members with LINSTOR replicas first and the controller's last among them (main.tf's local.linstor_target),
# then the diskless ones, which need their peers on the controller's version to attach their replicas again
_order: (onpath 'incus') (onpath 'jq') (onpath 'tofu')
    #!/usr/bin/env bash
    set -euo pipefail
    controller=$(tofu -chdir={{ quote(justfile_directory()) }} console -lock=false <<<'local.linstor_target' \
      | tr -d '"')
    members=$(incus cluster list -f csv -c n | sort)
    disks=() diskless=()
    for m in $members; do
      if [ "$m" = "$controller" ]; then continue; fi
      linstor=$(incus query "/os/1.0/system/storage?target=$m" \
        | jq 'any(.config.pools[]?.volumes[]?; .use == "linstor")')
      if [ "$linstor" = true ]; then
        disks+=("$m")
      else
        diskless+=("$m")
      fi
    done
    order=("${disks[@]}" "$controller" "${diskless[@]}")
    echo "${order[*]}"

# the newest build a member runs or has staged, fails unless every member runs or has staged it
[no-exit-message]
_target: (onpath 'incus') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    builds=$(for m in $(incus cluster list -f csv -c n); do
      incus query "/os/1.0?target=$m" \
        | jq -r --arg m "$m" '"\($m) \(.environment.os_version) \(.environment.os_version_next)"' || exit 1
    done)
    target=$(awk '{ print $2; print $3 }' <<<"$builds" | sort | tail -1)
    behind=$(awk -v t="$target" '$2 != t && $3 != t { print $1 }' <<<"$builds")
    if [ -n "$behind" ]; then
      error "$target isn't staged on ${behind//$'\n'/ }, run: just os stage"
    fi
    echo "$target"

# the LINSTOR version the member starts at its next boot, fails unless incus-linstor is pinned there
[no-exit-message]
_staged member: (onpath 'incus') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    app=$(incus query '/os/1.0/applications/incus-linstor?target={{ member }}')
    if ! jq -e .config.pin_current_versions <<<"$app" >/dev/null; then
      error "incus-linstor isn't pinned on {{ member }}, run: tofu apply -target=null_resource.os_linstor_pin"
    fi
    jq -r '.state.friendly_version | split(" ")[0]' <<<"$app"

[no-exit-message]
_linstor-matches member:
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    staged=$({{ just }} os::_staged {{ member }})
    controller=$({{ just }} os::_controller-version)
    if [ "$staged" != "$controller" ]; then
      error "{{ member }} would boot LINSTOR $staged but the controller runs $controller"
    fi

# resource definition, name, KiB over and members of every volume whose DRBD device grew past its exact size
[no-exit-message]
_drifted: (onpath 'incus') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    defined=$({{ linstor }} volume-definition list | jq -r '.[0][] | select(.props["DrbdOptions/ExactSize"] == "true")
      | .name as $rd | (.props["Aux/Incus/name"] // .name | sub("^incus-(volume-)?"; "")) as $name
      | .volume_definitions[]
      | [(.layer_data[] | select(.type == "DRBD") | .data.minor_number), .size_kib, $rd, $name] | @tsv')
    if [ -z "$defined" ]; then exit 0; fi

    # any running container sees its member's block devices in /sys, file pull needs no shell in it
    instances=$(incus list --all-projects -f csv -c e,n,L,s,t)
    holders=$({{ linstor }} resource list | jq -r '.[0][].node_name' | sort -u)
    sizes=$(for m in $(incus cluster list -f csv -c n); do
      # diskless resources go away with the last instance using them, so a member without any has no DRBD device
      grep -qxF "$m" <<<"$holders" || continue
      if ! read -r project probe < <(awk -F, -v m="$m" \
        '$3 == m && $4 == "RUNNING" && $5 ~ /^CONTAINER/ { print $1, $2; exit }' <<<"$instances"); then
        error "no running container on $m to read its DRBD devices through"
      fi
      cut -f1 <<<"$defined" | xargs -P 8 -I{} sh -c \
        "s=\$(incus file pull --project $project $probe/sys/block/drbd{}/size - 2>/dev/null) && echo $m {} \$s; exit 0"
    done)
    if [ -z "$sizes" ]; then
      error "couldn't read the size of any DRBD device"
    fi

    awk 'NR == FNR { size[$1] = $2; rd[$1] = $3; name[$1] = $4; next }
      ($2 in size) && $3 / 2 > size[$2] { over[$2] = $3 / 2 - size[$2]; on[$2] = on[$2] " " $1 }
      END { for (n in on) printf "%s\t%s\t%d\t%s\n", rd[n], name[n], over[n], on[n] }' \
      <(echo "$defined") <(echo "$sizes")

# a volume that grew past its exact size keeps that size, the shrink back needs whatever holds it open to let go
_undrift: (onpath 'incus')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    {{ just }} os::_drifted | while IFS=$'\t' read -r rd name over _; do
      info "$name keeps the $over KiB it grew past its exact size"
      {{ ctl }} linstor rd sp "$rd" DrbdOptions/ExactSize </dev/null >/dev/null
    done

# re-attaches the replicas that are behind, unused and have two up-to-date peers, DRBD then starts their resync over
[no-exit-message]
_unstick: (onpath 'incus') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    behind=$({{ linstor }} resource list | jq -r '
      def states: [.volumes[]?.state.disk_state // "unknown"];
      def uptodate: states | length > 0 and all(. == "UpToDate");
      def behind: states | any(test("^(SyncTarget|PausedSyncT|Inconsistent|Outdated)"));
      [.[0] | group_by(.name)[] | . as $replicas | .[]
        | select(behind and (.state.in_use | not))
        | select([$replicas[] | select(uptodate)] | length >= 2)
        | [.node_name, .name] | @tsv] | unique[]')
    if [ -z "$behind" ]; then
      error "no replica to re-attach, the ones behind are in use or lack two up-to-date peers"
    fi
    while IFS=$'\t' read -r node rd; do
      warning "$rd on $node stopped resyncing, re-attaching it"
      {{ ctl }} linstor resource deactivate "$node" "$rd" </dev/null >/dev/null
      {{ ctl }} linstor resource activate "$node" "$rd" </dev/null >/dev/null
    done <<<"$behind"

# the cluster's own services, the instances with the infra profile
[no-exit-message]
@_infra: (onpath 'incus') (onpath 'jq')
    incus query /1.0/profiles/infra | jq -r '.used_by // [] | .[] | ltrimstr("/1.0/instances/") | sub("\\?.*"; "")'

# name, stop priority, autostart priority and clean stop timeout of every other instance in that status
[no-exit-message]
_apps status: (onpath 'incus')
    #!/usr/bin/env bash
    set -euo pipefail
    infra=$({{ just }} os::_infra)
    incus list --project default -f csv \
      -c n,s,config:boot.stop.priority,config:boot.autostart.priority,config:boot.host_shutdown_timeout \
      | awk -F, -v status='{{ status }}' -v infra="$infra" '
        BEGIN { split(infra, names, "\n"); for (i in names) skip[names[i]] = 1 }
        $2 == status && !($1 in skip) { printf "%s\t%d\t%d\t%d\n", $1, $3, $4, ($5 == "" ? 30 : $5) }'

[no-exit-message]
_idle: (onpath 'incus') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    used=$({{ linstor }} resource list 2>/dev/null \
      | jq -r '.[0][] | select(.state.in_use) | "\(.node_name) \(.name) is in use"') \
      || { echo "the LINSTOR controller doesn't answer"; exit 1; }
    if [ -n "$used" ]; then
      echo "$used"
      exit 1
    fi

# run a check every 10 seconds until it passes, printing why it doesn't whenever that changes,
# a check exiting 2 means waiting won't help, LINSTOR unchanged for 5 minutes gets its stuck replicas
# re-attached once
_wait what check *args:
    #!/usr/bin/env bash
    set -uo pipefail
    {{ logger }}
    info "waiting for {{ what }}"
    check={{ quote(check) }} last='' since=$SECONDS reattached=false
    while :; do
      out=$({{ just }} os::{{ check }} {{ args }} 2>&1) && break
      if [ $? -eq 2 ]; then
        error "$out"
      fi
      if [ "$out" != "$last" ]; then
        more=$(($(wc -l <<<"$out") - 1))
        info "  ${out%%$'\n'*}$([ "$more" -eq 0 ] || echo " and $more more")"
        last=$out since=$SECONDS
      elif [ "$check" = synced ] && ((SECONDS - since >= 300)); then
        if $reattached; then
          error "LINSTOR hasn't changed for 5 minutes since re-attaching: ${out%%$'\n'*}"
        fi
        {{ just }} os::_unstick || exit 1
        reattached=true since=$SECONDS
      fi
      sleep 10
    done

[no-exit-message]
@_down member: (onpath 'incus')
    if timeout 30 incus query '/os/1.0?target={{ member }}' >/dev/null 2>&1; then \
      echo "{{ member }} is still up"; exit 1; \
    fi

[no-exit-message]
@_up member: (onpath 'incus') (onpath 'jq')
    timeout 30 incus query '/os/1.0?target={{ member }}' 2>/dev/null \
      | jq -e .environment.system_is_ready >/dev/null 2>&1 || { echo "{{ member }} is starting"; exit 1; }

[no-exit-message]
@_online member: (onpath 'incus')
    incus cluster list -f csv -c n,s 2>/dev/null | grep -qx '{{ member }},ONLINE' \
      || { echo "{{ member }} isn't back in the cluster"; exit 1; }

[no-exit-message]
_stopped:
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    stopped=$({{ just }} os::_apps STOPPED | cut -f1)
    if [ -n "$stopped" ]; then
      warning "$(wc -l <<<"$stopped") instances are stopped, start them with: just os start"
      exit 1
    fi
    success "every instance is running"

[no-exit-message]
_cluster-online: (onpath 'incus')
    #!/usr/bin/env bash
    set -euo pipefail
    if ! members=$(timeout 30 incus cluster list -f csv -c n,s 2>/dev/null); then
      echo "the cluster doesn't answer"
      exit 1
    fi
    offline=$(awk -F, '$2 != "ONLINE" { print $1 " is " $2 }' <<<"$members")
    if [ -n "$offline" ]; then
      echo "$offline"
      exit 1
    fi

[no-exit-message]
[positional-arguments]
_unreachable *members: (onpath 'ping')
    #!/usr/bin/env bash
    set -euo pipefail
    up=$(for m in "$@"; do ping -c 1 -W 2 "${m#*=}" >/dev/null 2>&1 && echo "${m%%=*}"; done || true)
    if [ -n "$up" ]; then
      echo "still answering: ${up//$'\n'/ }"
      exit 1
    fi

[no-exit-message]
@_satellite member: (onpath 'incus') (onpath 'jq')
    status=$({{ linstor }} node list 2>/dev/null \
      | jq -r '.[0][] | select(.name == "{{ member }}") | .connection_status' || true); \
    [ "$status" = ONLINE ] || { echo "{{ member }}'s satellite is ${status:-unknown}"; exit 1; }

# starts the ones still stopped on every try, a start fails while their storage pool or network isn't ready yet
[no-exit-message]
[positional-arguments]
_started *instances: (onpath 'incus')
    #!/usr/bin/env bash
    set -euo pipefail
    list=$(incus list --all-projects -f csv -c e,n,s)
    for i in "$@"; do
      if grep -qxF "${i%%/*},${i#*/},STOPPED" <<<"$list"; then echo "${i%%/*} ${i#*/}"; fi
    done \
      | xargs -r -P 16 -L 1 sh -c "incus start --project \"\$0\" \"\$1\" 2>&1 | sed -n \"1s|^|\$1: |p\"" \
      | sort || true
    {{ just }} os::_running "$@"

[no-exit-message]
[positional-arguments]
_running *instances: (onpath 'incus')
    #!/usr/bin/env bash
    set -euo pipefail
    list=$(incus list --all-projects -f csv -c e,n,s)
    missing=$(for i in "$@"; do grep -qxF "${i%%/*},${i#*/},RUNNING" <<<"$list" || echo "$i"; done)
    if [ -n "$missing" ]; then
      echo "not running yet: ${missing//$'\n'/ }"
      exit 1
    fi

# the member runs the build, and its satellite the controller's LINSTOR
[no-exit-message]
@_current member target: (onpath 'incus') (onpath 'jq') (_satellite member)
    running=$(incus query '/os/1.0?target={{ member }}' | jq -r .environment.os_version); \
    [ "$running" = '{{ target }}' ] || { echo "{{ member }} runs $running, not {{ target }}"; exit 1; }

[no-exit-message]
@_controller-version: (onpath 'incus')
    {{ ctl }} linstor controller version | sed -n 's/^linstor controller \([^;]*\);.*/\1/p' | grep .

[no-exit-message]
@_controller-is version:
    [ "$({{ just }} os::_controller-version 2>/dev/null)" = '{{ version }}' ] \
      || { echo "the controller doesn't run LINSTOR {{ version }} yet"; exit 1; }

[no-exit-message]
@_checked member before: (onpath 'incus') (onpath 'jq')
    incus query '/os/1.0/system/update?target={{ member }}' | jq -e --arg before '{{ before }}' \
      '.state.last_check != $before and (.state.status | startswith("Checking") | not)' >/dev/null \
      || { echo "{{ member }} is still checking"; exit 1; }
