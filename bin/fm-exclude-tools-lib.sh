#!/usr/bin/env bash
# fm-exclude-tools-lib.sh - shared parsing and runtime-support checks for
# config/crew-exclude-tools, sourced by bin/fm-spawn.sh and bin/fm-control.sh.
#
# docs/configuration.md "Worker tool exclusions" owns the file format and
# operator contract; bin/fm-spawn.sh's header owns launch-flag mechanics.
# Name verification belongs inside the worker's loaded-tool registry, never
# in an out-of-band server connection from these launch-time checks.

# shellcheck source=bin/fm-harness-permission-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-harness-permission-lib.sh"

# fm_exclude_tools_names <config-dir>: print the comma-joined names, empty when
# the file is absent or lists nothing. Non-zero with the reason on stderr when
# the file or an entry is invalid.
fm_exclude_tools_names() {
  local config=$1 file line names='' present
  file=$config/crew-exclude-tools
  present=$(perl -MErrno=ENOENT -e '
    if (lstat $ARGV[0]) { print 1 }
    elsif ($! == ENOENT) { print 0 }
    else { die "error: cannot inspect config/crew-exclude-tools: $!\n" }
  ' -- "$file") || return 1
  [ "$present" = 1 ] || return 0
  if [ ! -f "$file" ] || [ ! -r "$file" ]; then
    echo "error: config/crew-exclude-tools must be a readable regular file" >&2
    return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    case "$line" in
    '' | '#'*) continue ;;
    esac
    if [ -n "${line//[A-Za-z0-9_.-]/}" ]; then
      echo "error: config/crew-exclude-tools has a malformed entry '$line'; expected one tool name per line using only letters, digits, _ . and - (blank lines and # comment lines are allowed)" >&2
      return 1
    fi
    names="${names:+$names,}$line"
  done <"$file" || {
    echo "error: cannot read config/crew-exclude-tools" >&2
    return 1
  }
  printf '%s' "$names"
}

# fm_exclude_tools_agy_loads_none <names> [<dir>]: succeed only when no listed
# name can exist in an agy worker started in <dir>. agy's tools are its fixed
# built-ins, which are all lowercase snake_case (run_command, send_message,
# search_web), plus whatever its MCP servers and plugins add. So every entry
# must be an `mcp__` name or a capitalized Claude Code built-in name (which no
# agy built-in can match), and the agy CLI on PATH, asked from <dir> so a
# directory-scoped configuration is seen, must report in its own words that it
# has no MCP server configured and no plugin installed. Any other entry or
# answer, an error, or no agy at all fails, and the caller refuses.
fm_exclude_tools_agy_loads_none() {
  local names=$1 dir=${2:-.} name mcp plugins
  local IFS=,
  for name in $names; do
    case "$name" in
    mcp__*) ;;
    [A-Z]*) case "$name" in *[!A-Za-z0-9]*) return 1 ;; esac ;;
    *) return 1 ;;
    esac
  done
  [ -d "$dir" ] || return 1
  mcp=$(cd "$dir" && agy mcp list 2>/dev/null </dev/null) || return 1
  plugins=$(cd "$dir" && agy plugin list 2>/dev/null </dev/null) || return 1
  [ "$mcp" = "No MCP servers configured." ] && [ "$plugins" = "No plugins installed." ]
}

# fm_exclude_tools_check <harness> <raw-launch 0|1> <config-dir> [<dir>]:
# succeed when this launch can honor the home's list (empty list, a runtime
# that hides tools, agy proven to load none of them when started in <dir>, or
# OpenCode or omp under its worker permission mode with no listed name left
# available);
# otherwise refuse naming the file. Prints the names on stdout.
fm_exclude_tools_check() {
  local harness=$1 raw=$2 config=$3 dir=${4:-.} names mode
  names=$(fm_exclude_tools_names "$config") || return 1
  if [ -n "$names" ]; then
    if [ "$raw" = 1 ]; then
      echo "error: config/crew-exclude-tools lists tools to hide, but a raw launch command cannot hide tools; remove the entries or launch a runtime that supports them (claude, pi, pi-signed)" >&2
      return 1
    fi
    case "$harness" in
    claude | pi | pi-signed) ;;
    agy)
      # agy cannot hide a tool, but the list is still honored when agy loads
      # no MCP server and no plugin: then none of the named tools can reach
      # the worker. Said on stderr, so the list is never silently skipped.
      if fm_exclude_tools_agy_loads_none "$names" "$dir"; then
        echo "note: config/crew-exclude-tools is honored for agy because agy loads no MCP server and no plugin, so none of the listed tools exist in it" >&2
      else
        echo "error: config/crew-exclude-tools lists tools to hide, and agy cannot hide tools; an entry could name an agy tool, or agy reports an MCP server or plugin (or could not be asked), so this launch is refused rather than running with them available. Remove agy's servers and plugins, empty the file, or launch a runtime that supports exclusion (claude, pi, pi-signed)" >&2
        return 1
      fi
      ;;
    opencode)
      # The worker map (bin/fm-harness-permission-lib.sh) denies every tool it
      # does not name, and OpenCode drops a denied tool from the model's tool
      # list, so the list is honored when no entry names a tool the map keeps.
      mode=$(fm_harness_permission_mode "$config" opencode) || return 1
      if [ "$mode" = worker ] && fm_exclude_tools_worker_hides opencode "$names"; then
        echo "note: config/crew-exclude-tools is honored for opencode because its worker permission map removes every tool it does not name" >&2
      else
        echo "error: config/crew-exclude-tools lists tools to hide, and opencode hides tools only under config/opencode-permission-mode worker, whose map must not keep a listed name; set that mode, remove such an entry, or launch a runtime that supports exclusion (claude, pi, pi-signed)" >&2
        return 1
      fi
      ;;
    omp)
      # The worker mode launches omp with a fixed tool list and no MCP server
      # (bin/fm-harness-permission-lib.sh), so omp offers no other tool and the
      # list is honored when no entry names a tool that list keeps.
      mode=$(fm_harness_permission_mode "$config" omp) || return 1
      if [ "$mode" = worker ] && fm_exclude_tools_worker_hides omp "$names"; then
        echo "note: config/crew-exclude-tools is honored for omp because its worker mode offers only a fixed tool list and no MCP server" >&2
      else
        echo "error: config/crew-exclude-tools lists tools to hide, and omp hides tools only under config/omp-permission-mode worker, whose tool list must not keep a listed name; set that mode, remove such an entry, or launch a runtime that supports exclusion (claude, pi, pi-signed)" >&2
        return 1
      fi
      ;;
    *)
      echo "error: config/crew-exclude-tools lists tools to hide, but the $harness runtime cannot hide tools, so this launch is refused rather than running with them available; empty the file or launch a runtime that supports exclusion (claude, pi, pi-signed)" >&2
      return 1
      ;;
    esac
  fi
  printf '%s' "$names"
}

# fm_exclude_tools_worker_hides <opencode|omp> <names>: succeed when no listed
# name is a tool that harness's worker mode keeps available
# (fm_opencode_worker_tools, fm_omp_worker_tools).
fm_exclude_tools_worker_hides() {
  local names=$2 name kept
  kept=$("fm_$1_worker_tools")
  local IFS=,
  for name in $names; do
    if printf '%s\n' "$kept" | grep -qxF -- "$name"; then
      return 1
    fi
  done
}
