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

# _fm_exclude_tools_foreign_name <name>: succeed when <name> is an `mcp__`
# name or a capitalized ASCII letters-and-digits name (a Claude Code built-in
# such as SendMessage), which no lowercase snake_case agy or Codex built-in can
# match. The letters are spelled out because a bracket range such as [A-Z]
# follows the locale's collation in bash 3.2 and also matches lowercase.
_fm_exclude_tools_foreign_name() {
  case "$1" in
  mcp__*) return 0 ;;
  [ABCDEFGHIJKLMNOPQRSTUVWXYZ]*)
    case "$1" in
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789]*) return 1 ;;
    esac
    return 0
    ;;
  esac
  return 1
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
    _fm_exclude_tools_foreign_name "$name" || return 1
  done
  [ -d "$dir" ] || return 1
  mcp=$(cd "$dir" && agy mcp list 2>/dev/null </dev/null) || return 1
  plugins=$(cd "$dir" && agy plugin list 2>/dev/null </dev/null) || return 1
  [ "$mcp" = "No MCP servers configured." ] && [ "$plugins" = "No plugins installed." ]
}

# The one Codex release whose listing output and flag behavior the proof below
# was verified against, and the features its launches disable. A different
# version refuses instead of being trusted on a guess.
FM_EXCLUDE_TOOLS_CODEX_VERSION='codex-cli 0.179.0'
FM_EXCLUDE_TOOLS_CODEX_FEATURES='plugins apps skill_mcp_dependency_install'

# fm_exclude_tools_codex_reviewed <config-dir>: succeed only when this home
# selects a reviewed Codex posture (config/codex-permission-mode=restricted or
# config/codex-approval-mode=approve-for-me) rather than the bypass default.
# bin/fm-spawn.sh validates both files strictly; anything else here is bypass.
fm_exclude_tools_codex_reviewed() {
  local config=$1 value
  if [ -f "$config/codex-permission-mode" ]; then
    value=$(perl -0777 -pe 's/\A\s+|\s+\z//g' <"$config/codex-permission-mode" 2>/dev/null) || return 1
    [ "$value" != restricted ] || return 0
  fi
  if [ -f "$config/codex-approval-mode" ]; then
    value=$(perl -0777 -pe 's/\A\s+|\s+\z//g' <"$config/codex-approval-mode" 2>/dev/null) || return 1
    [ "$value" != approve-for-me ] || return 0
  fi
  return 1
}

# _fm_exclude_tools_codex <dir> <codex-home> <arg>...: run the codex on PATH
# from <dir>, under <codex-home> when one is given (a declared account's
# CODEX_HOME), with no stdin and no stderr. Only listing commands are passed.
_fm_exclude_tools_codex() {
  local dir=$1 home=$2
  shift 2
  if [ -n "$home" ]; then
    (cd "$dir" && CODEX_HOME=$home codex "$@") 2>/dev/null </dev/null
  else
    (cd "$dir" && codex "$@") 2>/dev/null </dev/null
  fi
}

# fm_exclude_tools_codex_flags <names> <config-dir> [<dir>] [<codex-home>]:
# print the launch flags that leave a Codex worker with no MCP server, plugin,
# or app (the only places a listed name can come from), and succeed only when
# Codex's own listings, run with exactly those flags, prove it. Codex cannot
# hide one tool, so the whole external tool surface is switched off instead.
#
# Refuses (non-zero, reason on stderr) when the home keeps Codex at its bypass
# approval default; an entry is not an `mcp__` name or a capitalized Claude
# Code built-in name (Codex's own tools are lowercase snake_case, and its MCP
# tools are mcp__<server>__<tool>, which disabling every server removes); the
# codex on PATH is not FM_EXCLUDE_TOOLS_CODEX_VERSION; a configured server name
# is not plain letters, digits, _ and -; or any listing fails, is not the
# shape that version prints, or still shows a server enabled, a plugin, or one
# of FM_EXCLUDE_TOOLS_CODEX_FEATURES on. Server names come from the operator's
# Codex configuration, so they are validated before they reach a flag, and
# only names and enabled states are read from the listings.
fm_exclude_tools_codex_flags() {
  local names=$1 config=$2 dir=${3:-.} home=${4:-} name version out feature
  local servers server raw
  local -a flags=()
  local refusal='error: config/crew-exclude-tools lists tools to hide, and Codex cannot hide a single tool, so a Codex launch is honored only when Codex itself proves its launch flags switch off every MCP server, plugin, and app'
  if ! fm_exclude_tools_codex_reviewed "$config"; then
    echo "error: config/crew-exclude-tools lists tools to hide, and Codex would run at its bypass approval default (--dangerously-bypass-approvals-and-sandbox); set config/codex-approval-mode to approve-for-me (or config/codex-permission-mode to restricted) before launching Codex with this list" >&2
    return 1
  fi
  local IFS=,
  for name in $names; do
    if ! _fm_exclude_tools_foreign_name "$name"; then
      echo "$refusal; an entry could name a Codex built-in tool (use only mcp__ names or capitalized Claude Code tool names), so this launch is refused" >&2
      return 1
    fi
  done
  IFS=$' \t\n'
  [ -d "$dir" ] || {
    echo "$refusal; the launch directory $dir does not exist, so this launch is refused" >&2
    return 1
  }
  version=$(_fm_exclude_tools_codex "$dir" "$home" --version) || version=''
  if [ "$version" != "$FM_EXCLUDE_TOOLS_CODEX_VERSION" ]; then
    echo "$refusal; that proof is verified only for $FM_EXCLUDE_TOOLS_CODEX_VERSION and the codex on PATH reports '${version:-nothing}', so this launch is refused" >&2
    return 1
  fi
  for feature in $FM_EXCLUDE_TOOLS_CODEX_FEATURES; do
    flags+=(--disable "$feature")
  done
  # Every configured server, by name only; a name outside the safe set refuses.
  raw=$(_fm_exclude_tools_codex "$dir" "$home" mcp list --json "${flags[@]}") || raw=''
  servers=$(printf '%s' "$raw" | perl -MJSON::PP -e '
    local $/; my $d = eval { JSON::PP->new->decode(<STDIN>) };
    exit 2 unless ref $d eq "ARRAY";
    for my $s (@$d) {
      exit 2 unless ref $s eq "HASH" && defined $s->{name} && !ref $s->{name};
      exit 3 unless $s->{name} =~ /\A[A-Za-z0-9_-]{1,64}\z/;
      print "$s->{name}\n";
    }') || {
    echo "$refusal; codex mcp list failed, printed an unknown shape, or named a server outside letters, digits, _ and -, so this launch is refused" >&2
    return 1
  }
  for server in $servers; do
    flags+=(-c "mcp_servers.$server.enabled=false")
  done
  raw=$(_fm_exclude_tools_codex "$dir" "$home" mcp list --json "${flags[@]}") || raw=''
  printf '%s' "$raw" | perl -MJSON::PP -e '
    local $/; my $d = eval { JSON::PP->new->decode(<STDIN>) };
    exit 2 unless ref $d eq "ARRAY";
    my %want = map { $_ => 1 } grep { length } split /\n/, $ARGV[0];
    my %seen;
    for my $s (@$d) {
      exit 2 unless ref $s eq "HASH" && defined $s->{name} && !ref $s->{name};
      exit 3 unless $want{$s->{name}};
      exit 3 unless JSON::PP::is_bool($s->{enabled}) && !$s->{enabled};
      $seen{$s->{name}} = 1;
    }
    exit 3 unless keys %seen == keys %want;
  ' "$servers" || {
    echo "$refusal; with the launch flags codex mcp list failed, printed an unknown shape, or still showed a server enabled, so this launch is refused" >&2
    return 1
  }
  raw=$(_fm_exclude_tools_codex "$dir" "$home" plugin list --json "${flags[@]}") || raw=''
  printf '%s' "$raw" | perl -MJSON::PP -e '
    local $/; my $d = eval { JSON::PP->new->decode(<STDIN>) };
    exit 2 unless ref $d eq "HASH" && ref $d->{installed} eq "ARRAY";
    for my $k (keys %$d) { exit 2 unless $k eq "installed" || $k eq "available" }
    exit 3 if @{$d->{installed}};
    exit 3 if exists $d->{available} && (ref $d->{available} ne "ARRAY" || @{$d->{available}});
  ' || {
    echo "$refusal; with the launch flags codex plugin list failed, printed an unknown shape, or still listed a plugin, so this launch is refused" >&2
    return 1
  }
  out=$(_fm_exclude_tools_codex "$dir" "$home" features list "${flags[@]}") || out=''
  for feature in $FM_EXCLUDE_TOOLS_CODEX_FEATURES; do
    if [ "$(printf '%s\n' "$out" | awk -v f="$feature" '$1 == f { n++; s = $NF } END { if (n == 1) print s }')" != false ]; then
      echo "$refusal; with the launch flags codex features list failed or did not show $feature off, so this launch is refused" >&2
      return 1
    fi
  done
  echo "note: config/crew-exclude-tools is honored for codex because its launch disables plugins, apps, and every configured MCP server, and codex's own listings confirm none remain" >&2
  for feature in "${flags[@]}"; do
    printf " '%s'" "$feature"
  done
}

# fm_exclude_tools_check <harness> <raw-launch 0|1> <config-dir> [<dir>]
# [<codex-home>]: succeed when this launch can honor the home's list (empty
# list, a runtime that hides tools, agy proven to load none of them when
# started in <dir>, OpenCode or omp under its worker permission mode with no
# listed name left available, or codex proven by fm_exclude_tools_codex_flags
# under <codex-home>); otherwise refuse naming the file. Prints the names on
# stdout; a codex launch takes its flags from fm_exclude_tools_codex_flags
# itself.
fm_exclude_tools_check() {
  local harness=$1 raw=$2 config=$3 dir=${4:-.} codex_home=${5:-} names mode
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
    codex) fm_exclude_tools_codex_flags "$names" "$config" "$dir" "$codex_home" >/dev/null || return 1 ;;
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
