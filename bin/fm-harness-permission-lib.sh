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
# listing, worktree-relative script execution (`bash <relative path>` and
# `./<relative path>` with no `..`, no absolute or home path, no flags other
# than `bash -n`, no quotes and no shell metacharacters), and common test and
# build runners. Every other action, MCP and
# plugin tools, subagents, web access, questions to the user and any other
# shell command is refused back to the model. OpenCode evaluates each command
# of a compound shell line separately (substitutions included) and the last
# matching rule wins, so carve-out and trailing deny patterns close flags,
# out-of-worktree paths, metacharacters, and known arbitrary-execution or
# arbitrary-write flags on otherwise allowed commands. The allow list is a
# scope guard, not containment: a permitted test, script, or build runner
# executes code the worker can edit, and OpenCode has no OS sandbox.
# Single quotes in the map are written as \u0027 so the JSON can ride the
# launch line's single-quoted OPENCODE_CONFIG_CONTENT unchanged.
#
# omp `worker` is the unattended omp mode, with the same shell allow list and
# deny patterns. omp's allow rules admit only one expansion-free command (no
# pipes, chains, groups or substitutions) and the first matching rule wins, so
# its rules run hard deny patterns (plus any redirect) first, then specific
# safe exceptions, then script carve-out denies, then the general allow list
# and the worker's one-command status, inbox and acknowledgement forms
# (bin/fm-worker-channel.sh), then a deny of everything; a compound line is
# refused. bin/fm-spawn.sh writes these settings to state/<id>.omp-worker.yml
# (JSON, which omp reads as YAML) and launches with --approval-mode write, a
# fixed tool list, no MCP server (omp serves MCP tools as bash tool commands
# ahead of every bash rule), URL reading, web search and the browser off, the
# task's directories as --add-dir and FM_OMP_WORKER_ROOTS, and the guard
# .omp/fm-worker-guard.ts, which refuses every approval prompt omp would still
# raise and keeps write and edit targets inside the worktree and those
# directories. fm_worker_shell_note is the launch-brief section that tells an
# OpenCode or omp worker under `worker` mode which shell forms are allowed,
# how to report status and handle the inbox (for omp, the one-command forms
# whose exact text and allow rules come from one place so they cannot drift),
# and to report a refused command once in a blocked line rather than retrying
# other spellings.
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
# fm_worker_shell_note <harness> <state-dir> <config-dir> <code-root> <task-id>
#   Prints the launch-brief section for an OpenCode or omp worker under `worker`
#   mode, listing allowed shell forms, status/inbox forms, and the refusal rule.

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
# _FM_WSH_ALLOW, _FM_WSH_SCRIPT_DENY, _FM_WSH_SPECIFIC_ALLOW, and _FM_WSH_DENY
# for both worker modes. Each harness orders the four tiers for its own
# matching rule (last-match-wins for OpenCode, first-match-wins for omp) so
# both evaluate the same allow/deny policy:
#   - _FM_WSH_ALLOW: general worker allow list, including `bash *` and `./*`
#   - _FM_WSH_SCRIPT_DENY: carve-outs on `bash` and `./` (bare commands, extra
#     spaces, flags such as `-c` or `-x`, absolute or `~` paths, quotes)
#   - _FM_WSH_SPECIFIC_ALLOW: narrower safe script forms (`bash -n *`, exact
#     worktree test paths) that override _FM_WSH_SCRIPT_DENY
#   - _FM_WSH_DENY: hard denies that always win over every allow rule (git/find
#     dangerous flags, `bash -n` with flags/absolute paths/quotes, `..`
#     traversal, and shell metacharacters on `bash` and `./`)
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
    date 'date *' pwd 'pwd -P' ls 'ls *'
    'bash *' './*'
    bin/fm-lint.sh 'bin/fm-lint.sh *'
    'make test' 'make test *' 'make check' 'make check *' 'npm test' 'npm test *' 'npm run test*'
    'npm run lint*' 'npm run build*' 'pnpm test*' 'yarn test*' 'bun test*' 'go test *' 'go vet *'
    'go build *' 'cargo test*' 'cargo check*' 'cargo build*' 'cargo clippy*' 'pytest*'
    'python3 -m pytest*' 'uv run pytest*'
  )
  _FM_WSH_SCRIPT_DENY=(
    bash './' './ *' 'bash -*' 'bash /*' 'bash ~*'
    "bash *'*" 'bash *"*' "./*'*" './*"*'
  )
  _FM_WSH_SPECIFIC_ALLOW=(
    'bash -n *' "bash $wt/tests/*" "bash '$wt/tests/*" "bash $q_wt/tests/*"
  )
  # Note: OpenCode's glob engine normalizes `\` against `/` on path matches, so
  # backslash is not placed in path-matching deny patterns here. Multi-space
  # patterns (`bash  *`, `bash -n  *`) are added only in OpenCode below because
  # omp collapses consecutive spaces in patterns (turning `bash  *` into a deny
  # of `bash *`) and already normalizes command spaces before matching.
  # shellcheck disable=SC2016 # literal glob patterns, not shell expansions
  _FM_WSH_DENY=(
    'git *--output*' 'git *--exec*' 'git rebase *-x*'
    'find *-exec*' 'find *-delete*' 'find *-ok*' 'find *-fprint*' 'find *-fls*'
    'bash -n -*' 'bash -n /*' 'bash -n ~*' "bash -n '*" 'bash -n "*'
    'bash *..*' './*..*'
    'bash *;*' 'bash *|*' 'bash *&*' 'bash *>*' 'bash *<*' 'bash *$*' 'bash *`*'
    'bash *(*' 'bash *)*' 'bash *{*' 'bash *}*' 'bash *[*' 'bash *]*'
    './*;*' './*|*' './*&*' './*>*' './*<*' './*$*' './*`*'
    './*(*' './*)*' './*{*' './*}*' './*[*' './*]*'
  )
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
    --argjson sdeny "$(_fm_perm_json_array "${_FM_WSH_SCRIPT_DENY[@]}" 'bash  *')" \
    --argjson sallow "$(_fm_perm_json_array "${_FM_WSH_SPECIFIC_ALLOW[@]}")" \
    --argjson deny "$(_fm_perm_json_array "${_FM_WSH_DENY[@]}" 'bash -n  *')" '
    def rules($v): map({(.): $v}) | add // {};
    {"*": "deny",
     "read": {"*": "allow", "*.env": "deny", "*.env.*": "deny", "*.env.example": "allow"},
     "glob": "allow", "grep": "allow", "list": "allow", "skill": "allow", "edit": "allow",
     "external_directory": ({"*": "deny"} + ($ext | rules("allow"))),
     "bash": ({"*": "deny"} + ($allow | rules("allow")) + ($sdeny | rules("deny"))
              + ($sallow | rules("allow")) + ($deny | rules("deny")))}') || return 1
  printf '%s\n' "${map//\'/\\u0027}"
}

# omp has no switch that turns MCP off, so the worker launch admits only this
# server name, which no configuration defines.
FM_OMP_WORKER_NO_MCP=fm-worker-no-mcp

fm_omp_worker_tools() {
  printf '%s\n' read edit write bash grep glob todo wait
}

# The omp worker's own status and inbox commands (bin/fm-worker-channel.sh),
# as the exact text fm_worker_shell_note tells the worker to run.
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
  for p in "${_FM_WSH_SPECIFIC_ALLOW[@]}"; do
    rules+=("allow" "$p")
  done
  for p in "${_FM_WSH_SCRIPT_DENY[@]}"; do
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

fm_worker_shell_note() {  # <harness> <state-dir> <config-dir> <code-root> <task-id>
  local harness=$1
  shift
  case "$harness" in
    opencode|omp) ;;
    *) return 1 ;;
  esac
  cat <<'EOF'
# Worker shell allow list
Your shell runs in unattended worker mode with a deny-first allow list and refuses every unlisted command without asking.
Use your file tools (`read`, `edit`, `write`, `glob`, `grep`) for reading, searching, and editing files instead of shell commands.
Allowed shell forms:
EOF
  if [ "$harness" = omp ]; then
    cat <<'EOF'
- Run one command per shell call, with no pipes, `&&` chains, `;` lists, redirects, groups, or `$()` / backtick substitutions.
EOF
  else
    cat <<'EOF'
- Run one command per shell call without chaining `&&`, `;`, `|`, redirects, groups, or `$()` / backtick substitutions (except the exact status and inbox commands from this brief, each run on its own).
EOF
  fi
  cat <<'EOF'
- Isolation check: run `pwd -P` and `git rev-parse --show-toplevel` as separate commands.
- Create your task branch: `git checkout -b <branch> --` (or `git switch -c <branch>`), optionally with `git -C <worktree>`.
- Local Git (`git` or `git -C <worktree>`): `status`, `diff`, `log`, `show`, `add`, `commit`, `rev-parse`, `branch --show-current`, `checkout -b`, `switch -c`, `restore`, `rm`, `mv`, `rebase`, `merge-base`, `ls-files`, `cat-file`, `blame`, `grep` (no `push`, `fetch`, `pull`, `checkout-index`, `ls-tree`, `--output`, `--exec`, or `rebase -x`).
- Run a test or project script inside this worktree: `bash <relative-path>` or `./<relative-path>` (no `..`, no leading `/` or `~`, no flags such as `-c` or `-x`, no quotes or shell metacharacters; syntax-check with `bash -n <relative-path>`), `bin/fm-lint.sh`, common test/build runners (`make test`/`check`, `npm`/`pnpm`/`yarn`/`bun` test/lint/build, `go test`/`vet`/`build`, `cargo test`/`check`/`build`/`clippy`, `pytest`, `python3 -m pytest`, `uv run pytest`), plus `pwd`, `pwd -P`, `ls`, `date`.
EOF
  if [ "$harness" = omp ]; then
    _fm_omp_channel_cmds "$@"
    cat <<'EOF'
- Status and inbox: use these one-command forms instead of the compound status line under Rules and the inbox `find` and `mv` commands under the instruction inbox; they do exactly the same thing:
EOF
    printf -- '- Report status: `%s '\''{state} [at=<epoch>]: {one short line}'\''`\n' "$_FM_OMP_STATUS_CMD"
    printf -- '- List the inbox: `%s`\n' "$_FM_OMP_INBOX_CMD"
    printf -- '- Acknowledge a handled message: `%s NNN.msg`\n' "$_FM_OMP_ACK_CMD"
    cat <<'EOF'
Run `date +%s` as its own command first and write the number it printed as `<epoch>`, read each message with your file-read tool, and keep the status text inside the single quotes free of single quotes and of the `>` character.
EOF
  else
    cat <<'EOF'
- Status and inbox: run `date +%s` as its own command first, then run the exact Rule 4 status command on its own (keep the single quotes around the status path and do not prefix it with another command or `&&`); list and acknowledge steering messages with the exact `find ... | sort -V` and `mv ...` commands from the instruction inbox section on their own, and read messages with your file-read tool.
EOF
  fi
  cat <<'EOF'
If a shell command is refused, do not retry it under other spellings, wrapper flags (`bash -c`, `bash -x`), or globs: use an allowed form above or your file tools, or report the refusal once in a `blocked [at=<epoch>]: {command and reason}` status line and stop.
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
