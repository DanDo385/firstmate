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
#   harness   tokens                 non-bypass launch
#   agy       bypass|sandbox         --mode auto --sandbox plus --add-dir grants
#                                    for the task's Firstmate channels and Git data
#   opencode  bypass|ask|worker      ask: a permission map that asks for shell,
#                                    network and outside-directory use;
#                                    worker: fm_opencode_worker_permission below
#   omp       bypass|ask|worker      ask: --approval-mode always-ask-cached;
#                                    worker: fm_omp_worker_launch_args below
#
# OpenCode `worker` is the unattended mode. Its map denies every action first
# and then allows only the worker loop, so no rule ever resolves to "ask" and
# nothing parks the worker waiting for a person: reads, searches, skills and
# edits; outside the worktree only this home's state/, the task's data/<id>
# and the code root's .agents/skills; and a shell allow list of local Git,
# the task's exact status, ledger, doorbell and inbox commands, read-only
# listing, and common test and build runners. Every other action, MCP and
# plugin tools, subagents, web access, questions to the user and any other
# shell command is refused back to the model. OpenCode evaluates each command
# of a compound shell line separately (substitutions included) and the last
# matching rule wins, so the trailing deny patterns close known arbitrary-
# execution or arbitrary-write flags on otherwise allowed commands. The allow
# list is a scope guard, not containment: a permitted test or build runner
# executes code the worker can edit, and OpenCode has no OS sandbox.
# Single quotes in the map are written as \u0027 so the JSON can ride the
# launch line's single-quoted OPENCODE_CONFIG_CONTENT unchanged.
#
# omp `worker` is the unattended omp mode, with the same shell allow list and
# deny patterns. omp's allow rules admit only one expansion-free command (no
# pipes, chains, groups or substitutions) and the first matching rule wins, so
# its rules run deny patterns (plus any redirect) first, then the allow list
# and the worker's one-command status, inbox and acknowledgement forms
# (bin/fm-worker-channel.sh), then a deny of everything; a compound line is
# refused. bin/fm-spawn.sh writes these settings to state/<id>.omp-worker.yml
# (JSON, which omp reads as YAML) and launches with --approval-mode write, a
# fixed tool list, no MCP server (omp serves MCP tools as bash tool commands
# ahead of every bash rule), URL reading, web search and the browser off, the
# task's directories as --add-dir and FM_OMP_WORKER_ROOTS, and the guard
# .omp/fm-worker-guard.ts, which refuses every approval prompt omp would still
# raise and keeps write and edit targets inside the worktree and those
# directories. fm_omp_worker_channel_note is the launch-brief section that
# tells such a worker to use the one-command forms; its commands and the allow
# rules come from one place so they cannot drift.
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
# fm_opencode_worker_permission <state-dir> <task-data-dir> <skills-dir> <worktree> <code-root> <task-id>
#   Prints the compact `worker` permission object; exits 1 when a granted
#   directory does not resolve.
# fm_opencode_worker_tools
#   Prints the OpenCode tool names the `worker` map leaves available, one per
#   line. OpenCode drops every other tool, MCP and plugin tools included, from
#   the model's tool list in that mode, which is how bin/fm-exclude-tools-lib.sh
#   honors config/crew-exclude-tools for it.
# fm_omp_worker_settings <state-dir> <config-dir> <worktree> <code-root> <task-id>
#   Prints the omp `worker` settings overlay as JSON.
# fm_omp_worker_launch_args <settings-file> <state-dir> <task-data-dir> <skills-dir> <code-root>
#   Prints the omp `worker` launch flags, one argument per line.
# fm_omp_worker_roots <state-dir> <task-data-dir> <skills-dir>
#   Prints the FM_OMP_WORKER_ROOTS JSON array; exits 1 when one does not resolve.
# fm_omp_worker_tools
#   Prints the omp `worker` tool list, one per line; it is also how
#   bin/fm-exclude-tools-lib.sh honors config/crew-exclude-tools for omp.
# fm_omp_worker_channel_note <state-dir> <config-dir> <code-root> <task-id>
#   Prints the launch-brief section with the worker's one-command forms.

fm_harness_permission_tokens() {  # <harness>
  case "$1" in
    agy) printf 'bypass sandbox' ;;
    opencode) printf 'bypass ask worker' ;;
    omp) printf 'bypass ask worker' ;;
    *) return 1 ;;
  esac
}

fm_opencode_worker_tools() {
  printf '%s\n' read glob grep list skill edit write patch shell bash
}

_fm_perm_sq() {  # <string> -> the string single-quoted the way fm-brief.sh quotes paths
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

_fm_perm_json_array() {  # <item>... -> one JSON array of strings
  if [ "$#" -eq 0 ]; then
    printf '[]'
    return 0
  fi
  printf '%s\0' "$@" | jq -cRs 'split("\u0000")[:-1]'
}

# _fm_worker_shell_lists <state-dir> <worktree> <code-root> <task-id>: set
# _FM_WSH_ALLOW and _FM_WSH_DENY to the worker shell allow list and the deny
# patterns that close arbitrary-execution or arbitrary-write flags on allowed
# commands. Both worker modes use the same lists; each harness orders them for
# its own matching rule.
_fm_worker_shell_lists() {  # <state-dir> <worktree> <code-root> <task-id>
  local state=$1 wt=$2 root=$3 id=$4 q_wt q_status q_inbox q_ledger q_bell p
  local -a git_sub=(status 'status *' diff 'diff *' log 'log *' show 'show *' 'add *' 'commit *'
    'rev-parse *' 'branch --show-current' 'checkout -b *' 'switch -c *' 'restore *' 'rm *' 'mv *'
    'rebase *' 'merge-base *' ls-files 'ls-files *' 'cat-file *' 'blame *' 'grep *')
  q_wt=$(_fm_perm_sq "$wt")
  q_status=$(_fm_perm_sq "$state/$id.status")
  q_inbox=$(_fm_perm_sq "$state/$id.inbox")
  q_ledger=$(_fm_perm_sq "$root/bin/fm-fleet-ledger.sh")
  q_bell=$(_fm_perm_sq "$root/bin/fm-watch-doorbell.sh")
  _FM_WSH_ALLOW=()
  for p in "${git_sub[@]}"; do
    _FM_WSH_ALLOW+=("git $p" "git -C $wt $p" "git -C $q_wt $p")
  done
  _FM_WSH_ALLOW+=(
    "echo * >> $q_status" "$q_ledger appended *" "$q_bell *" true
    "find $q_inbox -maxdepth 1 -name '*.msg'" "find $q_inbox -maxdepth 1 -name '*.msg' 2>/dev/null"
    'sort -V' "mv $q_inbox/* $q_inbox/handled/"
    date 'date *' pwd ls 'ls *' 'bash -n *'
    'bash tests/*' 'bash ./tests/*' "bash $wt/tests/*" "bash '$wt/tests/*" "bash $q_wt/tests/*"
    bin/fm-lint.sh 'bin/fm-lint.sh *' 'bash bin/fm-lint.sh' 'bash bin/fm-lint.sh *'
    'make test' 'make test *' 'make check' 'make check *' 'npm test' 'npm test *' 'npm run test*'
    'npm run lint*' 'npm run build*' 'pnpm test*' 'yarn test*' 'bun test*' 'go test *' 'go vet *'
    'go build *' 'cargo test*' 'cargo check*' 'cargo build*' 'cargo clippy*' 'pytest*'
    'python3 -m pytest*' 'uv run pytest*'
  )
  _FM_WSH_DENY=('git *--output*' 'git *--exec*' 'git rebase *-x*' 'find *-exec*' 'find *-delete*'
    'find *-ok*' 'find *-fprint*' 'find *-fls*')
}

fm_opencode_worker_permission() {  # <state-dir> <task-data-dir> <skills-dir> <worktree> <code-root> <task-id>
  local state=$1 data=$2 skills=$3 wt=$4 root=$5 id=$6 d real map
  local -a ext=()
  for d in "$state" "$data" "$skills"; do
    real=$(cd "$d" 2>/dev/null && pwd -P) || return 1
    ext+=("$d/*")
    [ "$real" = "$d" ] || ext+=("$real/*")
  done
  _fm_worker_shell_lists "$state" "$wt" "$root" "$id"
  map=$(jq -cn --argjson ext "$(_fm_perm_json_array "${ext[@]}")" \
    --argjson allow "$(_fm_perm_json_array "${_FM_WSH_ALLOW[@]}")" \
    --argjson deny "$(_fm_perm_json_array "${_FM_WSH_DENY[@]}")" '
    def rules($v): map({(.): $v}) | add // {};
    {"*": "deny",
     "read": {"*": "allow", "*.env": "deny", "*.env.*": "deny", "*.env.example": "allow"},
     "glob": "allow", "grep": "allow", "list": "allow", "skill": "allow", "edit": "allow",
     "external_directory": ({"*": "deny"} + ($ext | rules("allow"))),
     "bash": ({"*": "deny"} + ($allow | rules("allow")) + ($deny | rules("deny")))}') || return 1
  printf '%s\n' "${map//\'/\\u0027}"
}

# omp has no switch that turns MCP off, so the worker launch admits only this
# server name, which no configuration defines.
FM_OMP_WORKER_NO_MCP=fm-worker-no-mcp

fm_omp_worker_tools() {
  printf '%s\n' read edit write bash grep glob todo wait
}

# The omp worker's own status and inbox commands (bin/fm-worker-channel.sh),
# as the exact text fm_omp_worker_channel_note tells the worker to run.
_fm_omp_channel_cmds() {  # <state-dir> <config-dir> <code-root> <task-id>
  local q_bin
  q_bin=$(_fm_perm_sq "$3/bin/fm-worker-channel.sh")
  _FM_OMP_STATUS_CMD="$q_bin status $(_fm_perm_sq "$2") $(_fm_perm_sq "$1/$4.status")"
  _FM_OMP_INBOX_CMD="$q_bin inbox $(_fm_perm_sq "$1/$4.inbox")"
  _FM_OMP_ACK_CMD="$q_bin ack $(_fm_perm_sq "$1/$4.inbox")"
}

fm_omp_worker_settings() {  # <state-dir> <config-dir> <worktree> <code-root> <task-id>
  local state=$1 config=$2 wt=$3 root=$4 id=$5 p
  local -a rules=()
  _fm_worker_shell_lists "$state" "$wt" "$root" "$id"
  _fm_omp_channel_cmds "$state" "$config" "$root" "$id"
  for p in "${_FM_WSH_DENY[@]}" '*>*'; do
    rules+=("deny" "$p")
  done
  for p in "${_FM_WSH_ALLOW[@]}" "$_FM_OMP_STATUS_CMD *" "$_FM_OMP_INBOX_CMD" "$_FM_OMP_ACK_CMD *"; do
    rules+=("allow" "$p")
  done
  rules+=("deny" '*')
  jq -cn --argjson r "$(_fm_perm_json_array "${rules[@]}")" '
    {bash: {allowCompoundCommands: false,
            patterns: [range(0; $r | length; 2) as $i | {match: $r[$i + 1], approval: $r[$i]}]},
     tools: {restrictedFolders: []},
     fetch: {enabled: false}, web_search: {enabled: false}, browser: {enabled: false}}'
}

fm_omp_worker_roots() {  # <state-dir> <task-data-dir> <skills-dir>
  local d
  for d in "$@"; do
    (cd "$d" 2>/dev/null && pwd -P) >/dev/null || return 1
  done
  _fm_perm_json_array "$@"
}

fm_omp_worker_launch_args() {  # <settings-file> <state-dir> <task-data-dir> <skills-dir> <code-root>
  local tools
  tools=$(fm_omp_worker_tools | paste -sd, -)
  printf '%s\n' --approval-mode write --config "$1" --tools "$tools" --only-mcp "$FM_OMP_WORKER_NO_MCP" \
    --add-dir "$2" --add-dir "$3" --add-dir "$4" -e "$5/.omp/fm-worker-guard.ts"
}

fm_omp_worker_channel_note() {  # <state-dir> <config-dir> <code-root> <task-id>
  _fm_omp_channel_cmds "$@"
  cat <<'EOF'
# omp worker channel
Your shell runs only single commands from an allow list, with no pipes, `&&` chains, groups or substitutions, and refuses everything else.
So for the three actions below, use these one-command forms instead of the compound status line under Rules and the inbox `find` and `mv` commands under the instruction inbox; they do exactly the same thing:
EOF
  printf -- '- Report status: `%s '\''{state} [at=<epoch>]: {one short line}'\''`\n' "$_FM_OMP_STATUS_CMD"
  printf -- '- List the inbox: `%s`\n' "$_FM_OMP_INBOX_CMD"
  printf -- '- Acknowledge a handled message: `%s NNN.msg`\n' "$_FM_OMP_ACK_CMD"
  cat <<'EOF'
Run `date +%s` as its own command first and write the number it printed as the epoch, read each message with your file-read tool, and keep the status text inside the single quotes free of single quotes and of the `>` character.
EOF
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
