# Works with the restic repositories Backrest backs up to.

import '../common.just'

just := just_executable() + ' --justfile ' + quote(justfile())

[doc('list recipes (default)')]
@help:
    just --justfile {{ quote(justfile()) }} --list backup --unsorted --no-aliases

[arg('volume', help='Volume to restore, e.g. gotify-data')]
[arg('snapshot', help='Snapshot ID from the Backrest UI, or latest')]
[doc('overwrite a volume with a snapshot from the nas repo')]
restore volume snapshot: (onpath 'incus')
    incus exec -t backrest -- restore-volume {{ volume }} {{ snapshot }}

[arg('snapshot', help='Snapshot ID from the Backrest UI, or latest')]
[arg('file', long='file', help='A database export on this machine, to restore instead of a snapshot')]
[arg('yes', long='yes', value='true', help='Overwrite it without asking')]
[doc('overwrite the LINSTOR controller database with a snapshot from the nas repo, or an export')]
restore-linstor snapshot='' file='' yes='false': (onpath 'incus')
    #!/usr/bin/env bash
    set -euo pipefail
    {{ logger }}
    snapshot={{ quote(snapshot) }} file={{ quote(file) }} yes={{ yes }}
    if [ -n "$snapshot" ] && [ -n "$file" ]; then error "restore a snapshot or --file, not both"; fi
    if [ -z "$snapshot" ] && [ -z "$file" ]; then error "restore a snapshot, latest, or --file with an export"; fi
    # recipes run in backups/, a relative path is meant from where just was run
    if [ -n "$file" ] && [[ $file != /* ]]; then file={{ quote(invocation_directory()) }}/$file; fi
    if [ -n "$file" ] && [ ! -s "$file" ]; then error "$file is missing or empty"; fi
    ctl() { incus exec linstor-controller -- "$@"; }
    member=$(incus list -f csv -c n,L | awk -F, '$1 == "linstor-controller" { print $2 }')
    [ -n "$member" ] || error "there is no linstor-controller instance"
    if [ "$yes" != true ] &&
      ! yono "overwrite the LINSTOR controller's database? Incus can't manage LINSTOR volumes until it runs again"; then
      error "didn't restore the LINSTOR controller"
    fi

    # everything that can fail comes before the controller stops: the package, the version and the export
    # the satellites only talk to a controller of their exact version, the one their members have staged
    version=$({{ just }} os::_staged "$member")
    ctl apt-get update -qq
    pkg=$(ctl apt-cache madison linstor-controller \
      | awk -v v="$version-" 'index($3, v) == 1 && !p { p = $3 } END { print p }')
    [ -n "$pkg" ] || error "linstor-controller $version isn't in LINBIT's repository"
    apt_install() {
      ctl env DEBIAN_FRONTEND=noninteractive apt-get install -qq -y --allow-downgrades --allow-change-held-packages \
        "$@" "linstor-controller=$pkg" "linstor-common=$pkg"
    }
    apt_install --download-only

    if [ -n "$file" ]; then
      info "copying the database export from $file"
      ctl sh -c 'cat > /var/lib/linstor/restore.json' <"$file"
    else
      info "copying the database export from the $snapshot snapshot of the nas repo"
      if ! incus exec backrest -- env RESTIC_PASSWORD_FILE=/etc/backrest/restic.password restic -r /repos/nas \
          dump "$snapshot" --tag plan:linstor-nas /var/lib/backup/db/linstor-controller.json \
          | ctl sh -c 'cat > /var/lib/linstor/restore.json' || ! ctl test -s /var/lib/linstor/restore.json; then
        ctl rm -f /var/lib/linstor/restore.json
        error "the $snapshot snapshot has no LINSTOR database export"
      fi
    fi

    info "stopping the controller, snapshotting it as before-restore and installing LINSTOR $version"
    ctl systemctl stop linstor-controller
    incus snapshot create linstor-controller before-restore --reuse --expiry 7d
    apt_install
    ctl apt-mark hold linstor-controller linstor-common >/dev/null
    # a version change restarts it
    ctl systemctl stop linstor-controller

    info "importing the database"
    # the old database may come from a newer version, which the installed one can't import into
    ctl sh -c 'mkdir -p /var/lib/linstor/before-restore && for f in /var/lib/linstor/linstordb.*; do
      [ ! -e "$f" ] || mv -f "$f" /var/lib/linstor/before-restore/; done'
    # its output may quote the database, which holds the DRBD secrets
    if ! ctl sh -c '/usr/share/linstor-server/bin/linstor-database import-db /var/lib/linstor/restore.json \
        > /var/log/linstor-controller/import-db.log 2>&1'; then
      error "import-db failed, its log is /var/log/linstor-controller/import-db.log in linstor-controller"
    fi
    ctl rm -f /var/lib/linstor/restore.json
    ctl systemctl enable --now linstor-controller
    ctl timeout 300 sh -c 'until linstor controller version >/dev/null 2>&1; do sleep 2; done' \
      || error "the LINSTOR controller doesn't answer"
    success "LINSTOR database imported, comparing it with Incus"
    {{ just }} os::orphans
