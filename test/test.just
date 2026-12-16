# A throwaway copy of the cluster on IncusOS VMs.

import '../common.just'

# the rehearsals of maintenance.md, run unattended
mod scenario 'scenario.just'

set working-directory := '..'

# everything a test run writes, TEST_OUT moves it out of the checkout
test_out := absolute_path(env('TEST_OUT', module_directory() / 'out'))

test_env := 'out=' + quote(test_out) + "\n" + '. ' + quote(source_directory() / 'env.sh')
overlay := 'out=' + quote(test_out) + "\n" + '. ' + quote(source_directory() / 'overlay.sh')
vms := 'out=' + quote(test_out) + "\n" + '. ' + quote(source_directory() / 'vms.sh')

# what the bootstraps leave out, the infra modules the test cluster runs
targets := '-target=null_resource.post_server -target=null_resource.os_kernel -target=null_resource.os_linstor_pin' + \
  ' -target=module.linstor -target=module.ovn'

[doc('list the recipes (default)')]
@help:
    just --justfile {{ quote(justfile()) }} --list test --unsorted --no-aliases

[doc('build the test cluster from nothing, or finish building it, and snapshot it as bootstrapped')]
up: host vm stage
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}
    {{ vms }}
    {{ test_env }}
    test_just() { {{ just_executable() }} --justfile {{ quote(justfile()) }} test "$@"; }

    in_test_env tofu init -input=false >/dev/null

    # a spare's directory is rendered aside, it joins only when a scenario adds it
    mapfile -t nodes < <(find "$out/rendered/incus" -mindepth 1 -maxdepth 1 -name 'node-*' -printf '%f\n' | sort)
    for node in "${nodes[@]}"; do test_just install "$node"; done
    test_just wait

    if in_test_env incus cluster list test: -f csv >/dev/null 2>&1; then
      info "the cluster is already formed"
    else
      in_test_env just bootstrap cluster --yes
    fi
    in_test_env just bootstrap remote
    in_test_env just bootstrap storage --yes

    # state list fails on a state that was never written
    state=
    if [ -e "$out/state/terraform.tfstate" ]; then state=$(in_test_env tofu state list); fi
    if grep -qxF null_resource.post_server <<<"$state"; then
      info "bootstrap server already ran"
    else
      in_test_env just bootstrap server -auto-approve
    fi
    if grep -qxF module.linstor.null_resource.post_linstor <<<"$state"; then
      info "bootstrap linstor already ran"
    else
      in_test_env just bootstrap linstor --yes
    fi

    test_just apply
    test_just wait
    if [ -d "$out/snapshots/bootstrapped" ]; then
      mapfile -t missing < <(missing_snapshot bootstrapped "$out/snapshots/bootstrapped/installed")
      if [ ${#missing[@]} -gt 0 ]; then
        error "snapshot 'bootstrapped' is missing on ${missing[*]}, take it again or start over with just test down"
      fi
      info "snapshot 'bootstrapped' already exists"
    else
      test_just snapshot bootstrapped
    fi
    success "the test cluster is up"

[doc('check that this machine can run the test cluster')]
host:
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    missing=()

    if [ ! -r /dev/kvm ] || [ ! -w /dev/kvm ]; then
      missing+=("/dev/kvm isn't accessible, the VMs need KVM")
    fi
    # incus starts swtpm for the VMs TPM, go builds flasher-tool for bootstrap image
    for tool in incus swtpm rsync go; do
      if ! command -v "$tool" >/dev/null; then missing+=("$tool isn't on PATH"); fi
    done
    if command -v go >/dev/null; then
      gobin=$(go env GOBIN)
      gobin=${gobin:-$(go env GOPATH)/bin}
      if [[ :$PATH: != *":$gobin:"* ]]; then
        missing+=("$gobin isn't on PATH, needed for bootstrap image building")
      fi
    fi

    if ! info=$(timeout 10 incus info local: 2>&1); then
      missing+=("the local Incus daemon doesn't answer: ${info##*$'\n'}")
    else
      if ! grep -q '^ *driver:.*qemu' <<<"$info"; then
        missing+=("the local Incus can't run VMs, it needs QEMU and UEFI firmware")
      fi
      if ! grep -q '^ *- name: btrfs$' <<<"$info"; then
        missing+=("the local Incus can't create btrfs pools, it needs btrfs-progs")
      fi
    fi

    if [ ${#missing[@]} -eq 0 ]; then
      success "this machine can run the test cluster"
      exit 0
    fi
    for m in "${missing[@]}"; do warning "$m"; done
    error "install what's missing and run this again, see docs/testing.md for details"

# TEST_OUT is created with a marker, and a directory without one is never used, down deletes it
_out:
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}

    if [ ! -e "$out" ] || [ -n "$(find "$out" -maxdepth 0 -type d -empty)" ]; then
      mkdir -p "$out"
      touch "$out/.selfhosted-test"
    fi
    if [ ! -e "$out/.selfhosted-test" ]; then
      error "$out isn't a test environment, it has no .selfhosted-test marker"
    fi

[doc('generate the test client certificate the nodes trust, once')]
cert: _out (onpath 'incus')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    conf={{ quote(test_out / 'incus') }}

    if [ -e "$conf/client.crt" ]; then exit 0; fi
    mkdir -p "$conf"
    INCUS_CONF=$conf incus remote generate-certificate
    success "generated the test client certificate in $conf"

[arg('args', help='tofu subcommand and its arguments, apply -auto-approve when empty')]
[doc('create the VMs, their disks, network and pool, and render the test values')]
[positional-arguments]
vm *args: cert (onpath 'tofu')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}

    # never the workstation's own client config, the provider stays on the local socket either way
    export INCUS_CONF=$out/incus TF_DATA_DIR=$out/vm/.terraform
    export TF_VAR_out=$out TF_VAR_secureboot=${TEST_SECUREBOOT:-false} TF_VAR_client_certificate
    TF_VAR_client_certificate=$(<"$out/incus/client.crt")

    mkdir -p "$out/vm"
    tofu -chdir=test init -input=false -backend-config="path=$out/vm/terraform.tfstate" >/dev/null
    if [ $# -eq 0 ]; then set -- apply -auto-approve; fi
    tofu -chdir=test "$@"

[doc('validate and lint the VM config')]
validate: _out (onpath 'tofu')
    #!/usr/bin/env bash
    set -euo pipefail
    export TF_DATA_DIR={{ quote(test_out / 'vm' / '.terraform') }}

    tofu -chdir=test init -backend=false -input=false >/dev/null
    tofu -chdir=test validate -lint=all

[doc('refresh the staged copy of the repository that test runs work in')]
stage: _out (onpath 'git') (onpath 'rsync')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}
    {{ overlay }}

    if [ ! -d "$out/rendered" ]; then error "nothing is rendered yet, run just test vm first"; fi
    if [ ! -e "$out/state.key" ]; then
      (umask 077 && head -c 48 /dev/urandom | base64 -w0 >"$out/state.key")
    fi

    # the overlay belongs to the environment, so hand edits made in the test shell outlive a refresh
    keep_overlay_edits
    while IFS= read -r -d '' file; do
      file=${file#./}
      if [ ! -e "$out/overlay/$file" ]; then
        mkdir -p "$(dirname "$out/overlay/$file")"
        cp "$out/rendered/$file" "$out/overlay/$file"
      fi
    done < <(cd "$out/rendered" && find . -type f -print0)

    staging=$(mktemp -d)
    trap 'rm -rf "$staging"' EXIT

    # what a commit would hold, uncommitted changes included, so ignored secrets never come along, and the
    # encrypted ones stay out because the key that opens them is plugged in
    git ls-files -z --cached --others --exclude-standard -- . ':(exclude)*.age' ':(exclude)incus/node-*' \
      | while IFS= read -r -d '' file; do
          if [ -e "$file" ] || [ -L "$file" ]; then printf '%s\0' "$file"; fi
        done \
      | rsync -a --from0 --files-from=- ./ "$staging/"
    # a scenario's edits to tracked files, replayed onto the checkout's version, which may have changed since
    mkdir -p "$out/edits"
    while IFS= read -r -d '' script; do
      file=${script#./}
      file=${file%.sed}
      # one line for each edit, as the scenario checked it when it made the edit
      while IFS= read -r edit; do
        if sed -e "$edit" "$staging/$file" | cmp -s - "$staging/$file"; then
          error "'$edit' in $out/edits/$file.sed changes nothing in the checkout's $file anymore," \
            "fix or delete that line, or run the scenario that made it again"
        fi
        sed -i -e "$edit" "$staging/$file"
      done <"$out/edits/$file.sed"
    done < <(cd "$out/edits" && find . -name '*.sed' -print0)
    while IFS= read -r -d '' file; do
      file=${file#./}
      mkdir -p "$(dirname "$staging/$file")"
      ln -sfn "$out/overlay/$file" "$staging/$file"
    done < <(cd "$out/overlay" && find . -type f -print0)
    # state.tf runs this name, production's script would decrypt the production passphrase
    ln -sfn test/passphrase.sh "$staging/state.key.sh"

    mkdir -p "$out/root"
    rsync -a --delete "$staging/" "$out/root/"

[arg('cmd', help='Command and its arguments')]
[doc('run a command in the staged copy, with nothing but the test environment')]
[positional-arguments]
run +cmd: stage
    #!/usr/bin/env bash
    set -euo pipefail
    {{ test_env }}

    in_test_env "$@"

[doc('open a shell in the staged copy, where incus, tofu and just talk to the test cluster')]
shell: stage
    #!/usr/bin/env bash
    set -euo pipefail
    {{ test_env }}

    in_test_env PS1='(test) \w \$ ' bash --norc -i

[doc('apply what the bootstraps leave out in the staged copy: kernel settings, the LINSTOR pin, LINSTOR and OVN')]
apply: stage (onpath 'tofu')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ test_env }}

    in_test_env tofu apply -auto-approve -input=false {{ targets }}

[arg('args', help='More tofu plan arguments, like -detailed-exitcode')]
[doc('plan what apply would change in the staged copy')]
[positional-arguments]
plan *args: stage (onpath 'tofu')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ test_env }}

    in_test_env tofu plan -input=false {{ targets }} "$@"

[arg('node', help='VM to install, node-1 to node-5')]
[doc('install IncusOS on a VM from an image built with its test seeds, once')]
install node: _out
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}
    {{ vms }}
    node={{ quote(node) }}

    if [ -e "$out/installed/$node" ]; then
      info "$node is already installed"
      exit 0
    fi

    image=$({{ just_executable() }} --justfile {{ quote(justfile()) }} test _image)
    {{ just_executable() }} --justfile {{ quote(justfile()) }} test run just bootstrap image "$node" --image "$image"
    mkdir -p "$out/images"
    mv "$out/root/incus-os-$node.img" "$out/images/$node.img"

    # a blank disk, TPM and firmware, IncusOS refuses to install over an earlier attempt
    {{ just_executable() }} --justfile {{ quote(justfile()) }} test vm
    if [ "$(vm_status "$node")" = RUNNING ]; then incus stop "local:$node" --force; fi
    incus snapshot restore "local:$node" empty
    # the restore brings back the config the VM was created with, and the VM config never updates secure boot
    {{ just_executable() }} --justfile {{ quote(justfile()) }} test vm
    incus config set "local:$node" security.secureboot="${TEST_SECUREBOOT:-false}"
    incus config device add "local:$node" install disk \
      source="$out/images/$node.img" io.bus=usb boot.priority=10
    incus start "local:$node"
    wait_agent "$node"
    wait_log "$node" "IncusOS was successfully installed"

    incus stop "local:$node" --timeout 120 || incus stop "local:$node" --force
    incus config device remove "local:$node" install
    incus start "local:$node"
    wait_agent "$node"
    wait_log "$node" "System is ready"

    mkdir -p "$out/installed"
    touch "$out/installed/$node"
    success "$node is installed"

[arg('node', help='VM to lose, node-1 to node-5')]
[doc('kill a node VM for good, as a machine that died, it stays stopped until it is installed again')]
lose node: _out
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}
    {{ vms }}
    node={{ quote(node) }}

    if [ "$(vm_status "$node")" = RUNNING ]; then incus stop "local:$node" --force; fi
    # wait and restore treat a node without its marker as one that isn't part of the cluster
    rm -f "$out/installed/$node"
    success "lost $node"

[doc('wait until every installed VM runs and its IncusOS is ready, then the cluster, LINSTOR and OVN')]
wait: _out (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}
    {{ vms }}
    {{ test_env }}

    mkdir -p "$out/installed"
    while IFS= read -r -d '' node; do
      wait_log "$node" "System is ready"
    done < <(find "$out/installed" -mindepth 1 -maxdepth 1 -printf '%f\0')
    success "every installed VM is ready"

    if ! in_test_env incus remote list -f json | jq -e 'has("test")' >/dev/null; then exit 0; fi

    # one line for each thing the cluster still lacks, none once it's up
    pending() {
      local online status servers central db centrals members member pools pool
      if ! online=$(in_test_env just os::_cluster-online 2>/dev/null); then
        printf '%s\n' "${online:-the cluster is offline}"
        return 0
      fi
      if in_test_env incus info linstor-controller >/dev/null 2>&1 &&
        ! in_test_env incus exec linstor-controller -n -- timeout 10 linstor controller version >/dev/null 2>&1; then
        echo "the LINSTOR controller doesn't answer"
      fi
      # a member retries a pool it couldn't start every 15 seconds, the linstor pool waits for the controller
      mapfile -t members < <(in_test_env incus cluster list -f csv -c n)
      mapfile -t pools < <(in_test_env incus storage list -f csv -c n)
      for member in "${members[@]}"; do
        for pool in "${pools[@]}"; do
          status=$(in_test_env incus query "/1.0/storage-pools/$pool?target=$member" 2>/dev/null | jq -r .status)
          if [ "$status" != Created ]; then echo "$member: the $pool pool is ${status:-unknown}"; fi
        done
      done
      mapfile -t centrals < <(in_test_env incus list -f csv -c n ovn-central-)
      for central in "${centrals[@]}"; do
        for db in ovnnb_db:OVN_Northbound ovnsb_db:OVN_Southbound; do
          status=$(in_test_env incus exec "$central" -n -- \
            ovs-appctl -t "/var/run/ovn/${db%:*}.ctl" cluster/status "${db#*:}" 2>/dev/null || true)
          servers=$(awk '/^Servers:/ { s = 1; next } s && /^ +[0-9a-f]+ \(/ { n++ } END { print n + 0 }' <<<"$status")
          if ! grep -qE '^Leader: ([0-9a-f]+|self)$' <<<"$status"; then
            echo "$central: ${db#*:} has no leader"
          elif [ "$servers" -ne ${#centrals[@]} ]; then
            echo "$central: ${db#*:} has $servers of ${#centrals[@]} servers"
          fi
        done
      done
    }

    deadline=$((SECONDS + 900))
    shown=
    while waiting=$(pending) && [ -n "$waiting" ]; do
      if [ "$waiting" != "$shown" ]; then
        while IFS= read -r line; do info "waiting: $line"; done <<<"$waiting"
        shown=$waiting
      fi
      if [ "$SECONDS" -ge "$deadline" ]; then error "the test cluster isn't up after 15 minutes"; fi
      sleep 10
    done
    success "the cluster is online with every storage pool, its LINSTOR controller and OVN databases answer"

[arg('name', help='Snapshot name, an existing one is replaced')]
[doc('stop every VM, snapshot them with the test state, overlay and client config, start them again')]
snapshot name: _out
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}
    {{ vms }}
    {{ overlay }}
    name={{ quote(name) }}

    if [ "$name" = empty ]; then
      error "'empty' is each VM's snapshot from before its first boot, install restores it"
    fi

    keep_overlay_edits
    mapfile -t all < <(incus list local: -f csv -c n)
    mapfile -t running < <(running_vms)
    stop_vms
    # snapshot create reads its config from stdin whenever that isn't a terminal, and waits for its end
    for vm in "${all[@]}"; do incus snapshot create "local:$vm" "$name" --reuse < /dev/null; done
    mapfile -t volumes < <(disks)
    for volume in "${volumes[@]}"; do
      incus storage volume snapshot create local:selfhosted-test "$volume" "$name" --reuse < /dev/null
    done

    # otherwise the state would describe the cluster a rehearsal left behind
    for dir in state overlay edits incus installed; do
      mkdir -p "$out/$dir" "$out/snapshots/$name/$dir"
      rsync -a --delete "$out/$dir/" "$out/snapshots/$name/$dir/"
    done

    success "took snapshot '$name' of ${#all[@]} VMs"
    if [ ${#running[@]} -gt 0 ]; then
      incus start "${running[@]}"
      {{ just_executable() }} --justfile {{ quote(justfile()) }} test wait
    fi

[arg('name', help='Snapshot name')]
[doc('stop every VM, restore a snapshot with its test state, overlay and client config, wait until ready')]
restore name: _out && wait
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}
    {{ vms }}
    {{ overlay }}
    name={{ quote(name) }}

    if [ ! -d "$out/snapshots/$name" ]; then error "there's no snapshot '$name'"; fi
    mapfile -t missing < <(missing_snapshot "$name" "$out/snapshots/$name/installed")
    if [ ${#missing[@]} -gt 0 ]; then
      error "snapshot '$name' is missing on ${missing[*]}, they were replaced since it was taken"
    fi

    mapfile -t running < <(running_vms)
    if [ ${#running[@]} -gt 0 ]; then incus stop "${running[@]}" --force; fi
    mapfile -t all < <(incus list local: -f csv -c n)
    for vm in "${all[@]}"; do
      # a lost node rebuilt since has none, it stays stopped as it isn't installed in the snapshot
      if has_snapshot "$vm" "$name"; then incus snapshot restore "local:$vm" "$name"; fi
    done
    mapfile -t volumes < <(disks)
    for volume in "${volumes[@]}"; do
      incus storage volume snapshot restore local:selfhosted-test "$volume" "$name"
    done

    for dir in state overlay edits incus installed; do
      mkdir -p "$out/$dir" "$out/snapshots/$name/$dir"
      rsync -a --delete "$out/snapshots/$name/$dir/" "$out/$dir/"
    done
    # an edit that replaced an overlay link belongs to the moment restored away, the next refresh links it again
    mapfile -t edited < <(overlay_edits)
    for file in "${edited[@]}"; do rm -f "$out/root/$file"; done

    mapfile -t installed < <(find "$out/installed" -mindepth 1 -maxdepth 1 -printf 'local:%f\n')
    if [ ${#installed[@]} -gt 0 ]; then incus start "${installed[@]}"; fi
    info "restored snapshot '$name'"

[doc('stop every VM and the tofu providers a killed run left behind, until start')]
stop: _out
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}
    {{ vms }}

    stop_vms
    success "every VM is stopped"

    # a tofu killed mid-run leaves its providers running, with no tofu running in the test none of them is needed
    in_test() {
      while read -r pid; do
        if [[ $(readlink "/proc/$pid/cwd" 2>/dev/null) == "$out"/* ]]; then echo "$pid"; fi
      done
    }
    mapfile -t tofu < <(pgrep -x tofu | in_test)
    mapfile -t providers < <(pgrep -f /terraform-provider- | in_test)
    if [ ${#tofu[@]} -gt 0 ]; then
      warning "tofu still runs in the test environment, its providers stay"
    elif [ ${#providers[@]} -gt 0 ]; then
      kill "${providers[@]}"
      info "stopped ${#providers[@]} providers a killed tofu left behind"
    fi

[doc('start the installed VMs that are stopped, wait until ready')]
start: _out && wait
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}
    {{ vms }}

    # a lost node isn't installed and stays stopped
    mkdir -p "$out/installed"
    stopped=()
    while IFS= read -r -d '' vm; do
      if [ "$(vm_status "$vm")" != RUNNING ]; then stopped+=("local:$vm"); fi
    done < <(find "$out/installed" -mindepth 1 -maxdepth 1 -printf '%f\0')
    if [ ${#stopped[@]} -gt 0 ]; then incus start "${stopped[@]}"; fi

[doc('delete the VMs, their disks, the network, the pool, the project and TEST_OUT, except the cached IncusOS image')]
down:
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}

    if [ ! -e "$out" ]; then
      success "there's no test environment in $out"
      exit 0
    fi
    # TEST_OUT could point anywhere, only a directory a test recipe created gets deleted
    if [ ! -e "$out/.selfhosted-test" ]; then
      error "$out has no .selfhosted-test marker, it isn't a test environment"
    fi
    if [ -z "$(find "$out" -mindepth 1 -maxdepth 1 ! -name cache ! -name .selfhosted-test -print -quit)" ]; then
      success "there's no test environment in $out, only the cached IncusOS image"
      exit 0
    fi

    if [ -e "$out/vm" ]; then
      {{ just_executable() }} --justfile {{ quote(justfile()) }} test vm destroy -auto-approve
    fi
    find "$out" -mindepth 1 -maxdepth 1 ! -name cache ! -name .selfhosted-test -exec rm -rf -- {} +
    success "deleted the test environment, the cached IncusOS image stays for the next up"

[doc('down, then delete TEST_OUT with the cached IncusOS image')]
clean: down
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}

    if [ ! -e "$out" ]; then exit 0; fi
    if [ ! -e "$out/.selfhosted-test" ]; then
      error "$out has no .selfhosted-test marker, it isn't a test environment"
    fi
    rm -rf "$out"
    success "deleted $out, the cached IncusOS image included"

# prints the IncusOS image every install of the environment builds from, the newest stable release when the environment
# is new, its own release after that, as bootstrap join refuses a node whose Incus or LINSTOR differs from the cluster's
_image: _out (onpath 'curl') (onpath 'jq') (onpath 'sha256sum') (onpath 'gzip')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    out={{ quote(test_out) }}
    cache=$out/cache
    server=https://images.linuxcontainers.org/os

    mkdir -p "$cache"
    version=
    if [ -e "$out/incusos" ]; then version=$(<"$out/incusos"); fi
    if [ -n "$version" ] && [ -e "$cache/IncusOS_$version.img" ]; then
      echo "$cache/IncusOS_$version.img"
      exit 0
    fi
    if ! index=$(curl -fsSL --retry 3 "$server/index.json"); then
      cached=$(find "$cache" -name 'IncusOS_*.img' -print -quit)
      if [ -z "$version" ] && [ -n "$cached" ]; then
        warning "couldn't reach $server, installing from the cached image"
        version=${cached##*/IncusOS_}
        echo "${version%.img}" >"$out/incusos"
        echo "$cached"
        exit 0
      fi
      error "couldn't reach $server for IncusOS ${version:-the newest stable release}"
    fi

    # the index lists the newest release first, flasher-tool takes the first stable one too
    release=$(jq -c --arg arch "$(uname -m)" --arg version "$version" 'first(.updates[]
      | select(if $version == "" then .channels | index("stable") else .version == $version end)
      | {version} + (.files[] | select(.component == "os" and .type == "image-raw" and .architecture == $arch))
    ) // empty' <<<"$index")
    if [ -z "$release" ]; then
      error "IncusOS $version isn't on $server anymore, start over with just test down and up"
    fi
    version=$(jq -r .version <<<"$release")
    image=$cache/IncusOS_$version.img
    if [ -e "$image" ]; then
      info "IncusOS $version is cached"
      echo "$version" >"$out/incusos"
      echo "$image"
      exit 0
    fi

    info "downloading IncusOS $version"
    curl -fL --retry 3 --progress-bar -o "$cache/download.gz" "$server/$version/$(jq -r .filename <<<"$release")"
    if ! sha256sum --check --status <<<"$(jq -r .sha256 <<<"$release")  $cache/download.gz"; then
      rm "$cache/download.gz"
      error "the IncusOS $version download doesn't match the index's checksum"
    fi
    gzip -dc "$cache/download.gz" >"$cache/download.img"
    rm "$cache/download.gz"
    # only the environment's own release is kept
    find "$cache" -name 'IncusOS_*.img' -delete
    mv "$cache/download.img" "$image"
    echo "$version" >"$out/incusos"
    success "cached IncusOS $version"
    echo "$image"
