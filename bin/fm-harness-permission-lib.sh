#!/usr/bin/env bash
# fm-harness-permission-lib.sh - per-harness worker permission modes.
#
# config/<harness>-permission-mode (optional, local, gitignored) selects how
# bin/fm-spawn.sh launches that harness's workers: crewmates, scouts, and
# relaunches. Absent, or the token `bypass`, keeps the historical unrestricted
# launch so an unconfigured home is unchanged. docs/configuration.md "Worker
# permission modes" owns the meaning and eligibility of each mode; this header
# owns the tokens and mechanics.
#
#   harness   tokens          non-bypass launch
#   agy       bypass|sandbox  --mode auto --sandbox plus --add-dir grants for
#                             the task's Firstmate channels and Git data
#   opencode  bypass|ask      a permission map that asks for shell, network
#                             and outside-directory use
#   omp       bypass|ask      --approval-mode always-ask-cached
#
# Muse has no mode here: its sandbox cannot grant the task's Firstmate channels
# or Git data outside the worktree, and with the sandbox off its approval judge
# passes destructive commands, so docs/configuration.md marks it ineligible
# for supervised dispatch rather than offering a mode that only looks safe.
#
# The file holds one token, optionally followed by a newline. Any other
# content, an unreadable or non-regular file, or a dangling symlink refuses the
# launch before any mutation; Firstmate never falls back to bypass on a bad
# file.
#
# fm_harness_permission_mode <config-dir> <harness>
#   Prints the selected token (bypass when the file is absent); exits 1 naming
#   the problem on stderr.

fm_harness_permission_tokens() {  # <harness>
  case "$1" in
    agy) printf 'bypass sandbox' ;;
    opencode | omp) printf 'bypass ask' ;;
    *) return 1 ;;
  esac
}

fm_harness_permission_mode() {  # <config-dir> <harness>
  local dir=$1 harness=$2 file tokens mode t
  tokens=$(fm_harness_permission_tokens "$harness") || {
    printf 'bypass\n'
    return 0
  }
  file="$dir/$harness-permission-mode"
  if [ ! -e "$file" ] && [ ! -L "$file" ]; then
    printf 'bypass\n'
    return 0
  fi
  if [ ! -f "$file" ] || [ ! -r "$file" ]; then
    echo "error: config/$harness-permission-mode must be a readable regular file holding one of: $tokens" >&2
    return 1
  fi
  if ! mode=$(perl -0777 -pe 's/\A\s+|\s+\z//g' <"$file"); then
    echo "error: could not read config/$harness-permission-mode" >&2
    return 1
  fi
  for t in $tokens; do
    if [ "$mode" = "$t" ]; then
      printf '%s\n' "$mode"
      return 0
    fi
  done
  echo "error: config/$harness-permission-mode holds '$mode'; accepted values are: $tokens (bypass is the default when the file is absent)" >&2
  return 1
}
