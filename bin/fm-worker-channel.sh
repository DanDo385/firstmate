#!/usr/bin/env bash
# fm-worker-channel.sh - a worker's status and steering-inbox commands, each as
# one literal command.
#
# A worker brief (bin/fm-brief.sh) tells every worker to report status with one
# compound shell line and to list its inbox with a pipeline. A harness whose
# allow rules match only a single command with no pipes, groups or
# substitutions (omp, under config/omp-permission-mode worker) would park or
# refuse those lines, so this script performs the same three actions as one
# command each. It is an additional form: the brief's compound lines stay the
# contract for every other harness, and bin/fm-harness-permission-lib.sh owns
# which workers are told to use this instead and the allow rules that admit it.
#
# Usage:
#   fm-worker-channel.sh status <config-dir> <status-file> <line>
#       Appends <line> to <status-file>, then records it in the opt-in fleet
#       ledger (bin/fm-fleet-ledger.sh appended) and rings the opt-in fast-wake
#       doorbell (bin/fm-watch-doorbell.sh), exactly as the brief's status line
#       does. The status file's directory is the home's state directory. A line
#       holding a newline is refused, because a status record is one line.
#   fm-worker-channel.sh inbox <inbox-dir>
#       Prints the path of every unhandled record (NNN.msg) in numeric order,
#       like the brief's `find ... | sort -V`; an absent inbox prints nothing.
#   fm-worker-channel.sh ack <inbox-dir> <NNN.msg>
#       Acknowledges one record by moving it into <inbox-dir>/handled/, like the
#       brief's `mv`. The name must be a record name in the inbox itself.
# Read a record's text with the harness's file tool, or fm_task_inbox_body.
# bin/fm-task-inbox-lib.sh owns the record format; nothing here restates it.
# Exits 2 on a usage error and 1 when the action fails.

set -u

_FM_WC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/fm-task-inbox-lib.sh
. "$_FM_WC_DIR/fm-task-inbox-lib.sh"
# shellcheck source=bin/fm-watch-doorbell.sh
. "$_FM_WC_DIR/fm-watch-doorbell.sh"

usage() {
  printf 'usage: %s status <config-dir> <status-file> <line>\n       %s inbox <inbox-dir>\n       %s ack <inbox-dir> <NNN.msg>\n' \
    "${0##*/}" "${0##*/}" "${0##*/}" >&2
  exit 2
}

case "${1:-}" in
  status)
    [ "$#" -eq 4 ] || usage
    config=$2 status_file=$3 line=$4
    case "$line" in
      *$'\n'*|*$'\r'*)
        echo "error: a status line must be one line" >&2
        exit 1
        ;;
    esac
    printf '%s\n' "$line" >>"$status_file" || exit 1
    if [ -e "$config/fleet-ledger" ]; then
      "$_FM_WC_DIR/fm-fleet-ledger.sh" appended "$config" "$status_file" >/dev/null 2>&1 || true
    fi
    fm_watcher_ring_doorbell "$(dirname "$status_file")" "$config" >/dev/null 2>&1 || true
    ;;
  inbox)
    [ "$#" -eq 2 ] || usage
    for f in "$2"/*.msg; do
      [ -f "$f" ] || continue
      n=$(fm_task_inbox_seq_of "${f##*/}") || continue
      printf '%s\t%s\n' "$n" "$f"
    done | LC_ALL=C sort -n -k1,1 | cut -f2-
    ;;
  ack)
    [ "$#" -eq 3 ] || usage
    case "$3" in
      */*) echo "error: '$3' is not a record name; pass the NNN.msg name the inbox listing printed" >&2; exit 1 ;;
    esac
    fm_task_inbox_seq_of "$3" >/dev/null || {
      echo "error: '$3' is not a record name; pass the NNN.msg name the inbox listing printed" >&2
      exit 1
    }
    [ -f "$2/$3" ] || { echo "error: no unhandled record $3 in $2" >&2; exit 1; }
    mv -- "$2/$3" "$2/handled/" || exit 1
    ;;
  -h|--help)
    sed -n '2,/^$/{s/^# \{0,1\}//;p;}' "$0"
    ;;
  *)
    usage
    ;;
esac
