#!/bin/bash
_log_bold=$(tput bold 2>/dev/null || :) _log_red=$(tput setaf 1 2>/dev/null || :)
_log_green=$(tput setaf 2 2>/dev/null || :) _log_yellow=$(tput setaf 3 2>/dev/null || :)
_log_blue=$(tput setaf 4 2>/dev/null || :) _log_magenta=$(tput setaf 5 2>/dev/null || :)
_log_reset=$(tput sgr0 2>/dev/null || :)

# CI runners timestamp every line of their log themselves.
_log_prefix() {
  if [ -t 2 ]; then _log_on=1; else _log_on=''; fi
  case ${CI:-} in
  '' | false) printf -v _log_prefix_text '[%(%T)T][%s]' -1 "${tag:-${0##*/}}" ;;
  *) printf -v _log_prefix_text '[%s]' "${tag:-${0##*/}}" ;;
  esac
}

info() {
  _log_prefix
  printf '%s\n' "${_log_on:+$_log_bold$_log_blue}$_log_prefix_text${_log_on:+$_log_reset} $*" >&2
}

success() {
  _log_prefix
  printf '%s\n' "${_log_on:+$_log_bold$_log_green}$_log_prefix_text${_log_on:+$_log_reset} $*" >&2
}

header() {
  _log_prefix
  printf '%s\n' "${_log_on:+$_log_bold$_log_magenta}$_log_prefix_text${_log_on:+$_log_reset} $*" >&2
}

warning() {
  _log_prefix
  printf '%s\n' "${_log_on:+$_log_yellow}$_log_prefix_text $*${_log_on:+$_log_reset}" >&2
}

fail() {
  _log_prefix
  printf '%s\n' "${_log_on:+$_log_red}$_log_prefix_text $*${_log_on:+$_log_reset}" >&2
  return 1
}

error() {
  fail "$@" || exit 1
}

prompt() {
  _log_prefix
  printf '%s ' "${_log_on:+$_log_bold$_log_yellow}$_log_prefix_text${_log_on:+$_log_reset} $*" >&2
}

yono() {
  local default=n choices='[y/N]' answer
  if [ "${1:-}" = -y ]; then
    default=y choices='[Y/n]'
    shift
  fi
  prompt "$* $choices"
  read -r answer || answer=
  case ${answer:-$default} in
  [Yy] | [Yy][Ee][Ss]) return 0 ;;
  *) return 1 ;;
  esac
}
