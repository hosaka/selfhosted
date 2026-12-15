#!/usr/bin/env just --justfile

import 'common.just'

[doc('list recipes (default)')]
@help:
    just --list --no-aliases

[doc('list recipes with submodules')]
@list:
    just --list --no-aliases --list-submodules

[arg('args', help='Recipe, or module and recipe, e.g. os reboot')]
[doc('show how to call a recipe')]
[no-exit-message]
@usage +args:
    just --usage {{ args }}

# cluster setup from scratch
mod bootstrap 'incus/bootstrap.just'

# cluster test harness on local VMs
mod test 'test/test.just'

[arg('args', help='Passed to tofu init')]
[doc('initialize tofu with the S3 state backend, `just decrypt` first')]
init *args: (onpath 'tofu') (onpath 'prek') (onpath 'git')
    prek install
    git config remote.origin.prune true
    tofu init -backend-config=state.s3.tfbackend {{ args }}

[arg('args', help='Passed to tofu validate')]
[doc('format, validate and lint the configuration')]
lint *args: (onpath 'tofu') (onpath 'git') && _lint-shell
    git ls-files --cached --others --exclude-standard '*.tf' '*.tfvars' '*.tftest.hcl' \
      | xargs tofu fmt -check -diff
    tofu validate -lint=all {{ args }}

# shellcheck every recipe of the justfile and its modules and the shell files next to them, which shfmt checks too,
# keeps recipe bodies under 120 columns
_lint-shell: (onpath 'shellcheck') (onpath 'shfmt') (onpath 'jq') (onpath 'git')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    failed=0 checked=0

    while IFS= read -r -d '' recipe && IFS= read -r -d '' script; do
      if ! shellcheck -s bash -f gcc - <<<"$script" | sed "s|^-:|$recipe:|"; then failed=1; fi
      checked=$((checked + 1))
    done < <(just --dump --dump-format json | jq --raw-output0 '
      def line: map(if type == "string" then . else "_just_" end) | join("");
      # a linewise recipe line may start with just prefixes
      def script($shebang): [.body[] | line | if $shebang then . else sub("^[@-]+"; "") end] | join("\n");
      def recipes($prefix): (.recipes[] | $prefix + .name, script(.shebang)),
        (.modules | to_entries[] | .key as $module | .value | recipes($prefix + $module + "::"));
      recipes("")')
    if [ "$checked" -eq 0 ]; then error "couldn't read the recipes from just --dump"; fi

    long=$(git ls-files '*.just' justfile \
      | xargs awk 'length > 120 && /^[ \t]/ { print FILENAME ":" FNR ": " length " columns" }')
    if [ -n "$long" ]; then
      echo "$long"
      failed=1
    fi

    mapfile -t specs < <(git ls-files '*.just' justfile | xargs -n1 dirname | sort -u | sed 's|.*|:(glob)&/*.sh|')
    mapfile -t scripts < <(git ls-files --cached --others --exclude-standard -- "${specs[@]}")
    if ! shellcheck -f gcc "${scripts[@]}"; then failed=1; fi
    if ! shfmt -i 2 -d "${scripts[@]}"; then failed=1; fi

    if [ "$failed" -ne 0 ]; then error "the justfiles or shell files need fixing"; fi
    success "every recipe and shell file passes shellcheck, and shfmt has nothing to change"

[arg('args', help='Passed to tofu plan')]
[arg('module', help='Module to plan, every one when empty')]
[doc('plan changes, optionally for one module')]
plan module='' *args: (onpath 'tofu')
    tofu plan {{ if module != '' { '-target=module.' + module } else { '' } }} {{ args }}

[arg('args', help='Passed to tofu apply')]
[arg('module', help='Module to apply, every one when empty')]
[doc('apply changes, optionally for one module')]
apply module='' *args: (onpath 'tofu')
    tofu apply {{ if module != '' { '-target=module.' + module } else { '' } }} {{ args }}

[arg('args', help='Passed to tofu destroy')]
[arg('module', help='Module to destroy')]
[doc('destroy the resources of a module')]
destroy module *args: (onpath 'tofu')
    tofu destroy -target=module.{{ module }} {{ args }}

# the VPS in front of the cluster
mod vps 'vps/vps.just'

# IncusOS management and automated updates
mod os 'incus/os.just'

# the public zone on deSEC
mod dns 'dns/dns.just'

[doc('follow logs of an instance')]
logs instance: (onpath 'incus')
    incus console --show-log {{ instance }}

[doc('stop an instance')]
stop instance: (onpath 'incus')
    incus stop {{ instance }}

[doc('restart an instance')]
restart instance: (onpath 'incus')
    incus restart {{ instance }}

[doc('delete cached images no instance was created from')]
prune: (onpath 'incus') (onpath 'jq')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    # Incus would expire them after 10 days, this frees the space now
    # projects without their own images use the default project's
    declare -A image_project
    while IFS=$'\t' read -r project own; do
      if [ "$own" = "true" ]; then image_project[$project]=$project; else image_project[$project]=default; fi
    done < <(incus project list -f json | jq -r '.[] | [.name, .config["features.images"] // "false"] | @tsv')

    declare -A used
    while IFS=, read -r project fingerprint; do
      if [ -n "$fingerprint" ]; then used["${image_project[$project]}/$fingerprint"]=1; fi
    done < <(incus list --all-projects -f csv -c e,config:volatile.base_image)

    # only images cached from a remote, imported and published ones never expire and stay
    prune=()
    total=0
    while IFS=$'\t' read -r project fingerprint size last_used source; do
      if [ -n "${used[$project/$fingerprint]:-}" ]; then continue; fi
      prune+=("$project $fingerprint")
      total=$((total + size))
      printf '%-9s %.12s %5s MiB  last used %s  %s\n' \
        "$project" "$fingerprint" $((size / 1048576)) "$last_used" "$source"
    done < <(for project in $(printf '%s\n' "${image_project[@]}" | sort -u); do
      incus image list --project "$project" -f json | jq -r --arg project "$project" '.[] | select(.cached)
        | [$project, .fingerprint, .size, .last_used_at[0:10], .update_source.alias // ""] | @tsv'
    done | sort -t $'\t' -k5,5)

    if [ ${#prune[@]} -eq 0 ]; then
      success "no unused images"
      exit 0
    fi

    yono "delete these ${#prune[@]} images ($((total / 1048576)) MiB)?" || exit 1

    for entry in "${prune[@]}"; do
      read -r project fingerprint <<<"$entry"
      incus image delete --project "$project" "$fingerprint"
    done
    success "deleted ${#prune[@]} images"

# restores from the backups
mod backup 'backups/backup.just'

[arg('files', help='Plaintext files or their .age copies, by default every plaintext that differs from its .age copy')]
[doc('encrypt files to the YubiKeys in recipients.txt')]
[positional-arguments]
encrypt *files: (onpath 'age') (onpath 'age-plugin-yubikey') (onpath 'git')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    if [ $# -gt 0 ]; then
      files=("${@%.age}")
    else
      mapfile -t files < <(git ls-files --cached --others --exclude-standard '*.age' | sed 's/\.age$//')
    fi

    # every encrypted file is decrypted again to check it
    if ! grep -qxFf <(grep '^age1' recipients.txt) <(age-plugin-yubikey --list 2>/dev/null); then
      error "no YubiKey from recipients.txt is plugged in"
    fi
    identities=$(age-plugin-yubikey --identity 2>/dev/null)
    age_decrypt() { age --decrypt --identity - "$1" <<<"$identities"; }

    # encrypt and decrypt copy the modification time over, when a plaintext and its .age copy differ the newer
    # one has the changes
    for f in "${files[@]}"; do
      if [ $# -eq 0 ]; then
        # not decrypted in this clone, or state.key which never is
        if [ ! -e "$f" ]; then continue; fi
        if cmp -s "$f" <(age_decrypt "$f.age"); then continue; fi
        if [ "$f.age" -nt "$f" ]; then
          warning "skipped $f: $f.age is newer, decrypt it first"
          continue
        fi
      fi
      if [ ! -f "$f" ]; then error "$f does not exist"; fi
      if ! git check-ignore -q "$f"; then
        error "$f is not ignored by git, add it to .gitignore before encrypting it"
      fi
      age --encrypt --armor --recipients-file recipients.txt "$f" >"$f.age.tmp"
      if ! cmp -s "$f" <(age_decrypt "$f.age.tmp"); then
        rm -f "$f.age.tmp"
        error "encrypted $f does not decrypt to the same content, left $f.age as it was"
      fi
      mv "$f.age.tmp" "$f.age"
      touch -r "$f" "$f.age"
      success "encrypted $f"
    done

[arg('files', help='Plaintext files or their .age copies, by default every .age file that differs from its plaintext')]
[doc('decrypt .age files with a plugged in YubiKey')]
[positional-arguments]
decrypt *files: (onpath 'age') (onpath 'age-plugin-yubikey') (onpath 'git')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}

    if [ $# -gt 0 ]; then
      files=("${@%.age}")
    else
      mapfile -t files < <(git ls-files --cached --others --exclude-standard '*.age' | sed 's/\.age$//')
    fi

    if ! grep -qxFf <(grep '^age1' recipients.txt) <(age-plugin-yubikey --list 2>/dev/null); then
      error "no YubiKey from recipients.txt is plugged in"
    fi
    identities=$(age-plugin-yubikey --identity 2>/dev/null)
    age_decrypt() { age --decrypt --identity - "$1" <<<"$identities"; }

    for f in "${files[@]}"; do
      if [ ! -f "$f.age" ]; then error "$f.age does not exist"; fi
      # `-decrypt` in .gitattributes keeps a secret off the disk, it's only ever decrypted where it's used
      if grep -q ': unset$' < <(git check-attr decrypt -- "$f.age"); then
        if [ $# -gt 0 ]; then error "$f is only kept encrypted (-decrypt in .gitattributes)"; fi
        continue
      fi
      if ! git check-ignore -q "$f"; then
        error "$f is not ignored by git, add it to .gitignore before decrypting it"
      fi
      if [ $# -eq 0 ] && [ -e "$f" ]; then
        if cmp -s "$f" <(age_decrypt "$f.age"); then continue; fi
        if [ "$f" -nt "$f.age" ]; then
          warning "skipped $f: it has changes, encrypt it first"
          continue
        fi
      fi
      # mktemp creates it 600, the decrypted content is never readable by others
      tmp=$(mktemp "$f.XXXXXX")
      if ! age_decrypt "$f.age" >"$tmp"; then
        rm -f "$tmp"
        error "could not decrypt $f"
      fi
      mv "$tmp" "$f"
      touch -r "$f.age" "$f"
      success "decrypted $f"
    done

# values for new services, OIDC clients and users
mod new 'new.just'
