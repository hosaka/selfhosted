#!/bin/bash
# shellcheck disable=SC2154 # out, the test environment's directory, comes with the line that sources this
#
# Sourced by the test recipes after `{{ logger }}`, `{{ overlay }}`.

# the overlay files the copy holds as files of their own, after an edit that writes a new file instead of through the
# link (sed -i, yq -i)
overlay_edits() {
  if [ ! -d "$out/overlay" ] || [ ! -d "$out/root" ]; then return 0; fi
  while IFS= read -r -d '' file; do
    file=${file#./}
    if [ -f "$out/root/$file" ] && [ ! -L "$out/root/$file" ]; then printf '%s\n' "$file"; fi
  done < <(cd "$out/overlay" && find . -type f -print0)
}

keep_overlay_edits() {
  local file
  while IFS= read -r file; do
    cp "$out/root/$file" "$out/overlay/$file"
    ln -sfn "$out/overlay/$file" "$out/root/$file"
    info "kept the edit of $file, it had replaced the link to the overlay"
  done < <(overlay_edits)
}
