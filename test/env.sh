#!/bin/bash
# shellcheck disable=SC2154 # out, the test environment's directory, comes with the line that sources this
#
# Sourced by the test recipes, `{{ test_env }}`.

# runs a command in the staged copy with only the variables a test run needs, so no production credential in the
# caller's environment comes along
in_test_env() (
  # bash -c at shell level 1 reads ~/.bashrc when stdin is a socket, as if sshd started it
  vars=(PATH="$PATH" HOME="$HOME" SHLVL=1)
  vars+=(TEST_OUT="$out" INCUS_CONF="$out/incus" TF_DATA_DIR="$out/tofu")
  # GOBIN keeps go install on PATH, where bootstrap image looks for flasher-tool
  for name in TERM LANG LC_ALL TF_CLI_CONFIG_FILE GOBIN; do
    if [ -n "${!name:-}" ]; then vars+=("$name=${!name}"); fi
  done
  cd "$out/root" || exit
  env -i "${vars[@]}" "$@"
)
