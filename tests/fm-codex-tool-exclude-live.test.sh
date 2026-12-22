#!/usr/bin/env bash
# Token-free installed Codex guard for config/crew-exclude-tools.
#
# The hermetic suites pin the proof's logic against a fake codex; only the real
# binary can show that its listings still answer in the shape the proof reads
# and still reflect --disable and -c mcp_servers.<name>.enabled=false. This
# guard runs fm_exclude_tools_codex_flags (bin/fm-exclude-tools-lib.sh) against
# the installed codex and the operator's own Codex configuration, which runs
# only `codex --version`, `codex mcp list --json`, `codex plugin list --json`,
# and `codex features list`: no session, exec, login, or model request. On
# macOS the run is wrapped in a sandbox profile that denies outbound network,
# so the listings cannot reach a remote catalog. It prints counts, never server
# or plugin names or any other configuration.
#
# Enabled by default wherever codex and perl are installed; a codex other than
# the version the proof was verified against fails naming that version, so an
# upgrade is re-verified rather than trusted. FM_CODEX_TOOL_EXCLUDE_LIVE=1
# makes an absent codex a failure, and =0 skips.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate default-on FM_CODEX_TOOL_EXCLUDE_LIVE codex perl

TMP_ROOT=$(fm_test_tmproot fm-codex-tool-exclude)
mkdir -p "$TMP_ROOT/config" "$TMP_ROOT/dir"
printf 'approve-for-me\n' > "$TMP_ROOT/config/codex-approval-mode"

# no_network <command...>: deny outbound network where the platform can.
no_network() {
  if command -v sandbox-exec >/dev/null 2>&1; then
    sandbox-exec -p '(version 1)(allow default)(deny network-outbound (remote ip))' "$@"
  else
    "$@"
  fi
}

version=$(no_network codex --version 2>/dev/null </dev/null) || version=''
expected=$(bash -c '. "$1"; printf %s "$FM_EXCLUDE_TOOLS_CODEX_VERSION"' _ "$ROOT/bin/fm-exclude-tools-lib.sh")
[ "$version" = "$expected" ] \
  || fail "installed codex reports '${version:-nothing}', but the exclusion proof is verified only for $expected; re-verify the listings and update FM_EXCLUDE_TOOLS_CODEX_VERSION"

configured=$(no_network codex mcp list --json 2>/dev/null </dev/null \
  | perl -MJSON::PP -e 'local $/; my $d = JSON::PP->new->decode(<STDIN>); print scalar(@$d)') \
  || fail "$version: codex mcp list --json did not print a JSON array"

err=$TMP_ROOT/proof.err
flags=$(no_network bash -c '. "$1"; fm_exclude_tools_codex_flags "mcp__plugin_github_github,SendMessage" "$2" "$3"' \
  _ "$ROOT/bin/fm-exclude-tools-lib.sh" "$TMP_ROOT/config" "$TMP_ROOT/dir" 2>"$err") \
  || fail "$version: the exclusion proof refused against the installed codex: $(cat "$err")"
case "$flags" in
*"'--disable' 'plugins' '--disable' 'apps' '--disable' 'skill_mcp_dependency_install'"*) ;;
*) fail "$version: the proof did not return the plugin, app, and skill-install switches" ;;
esac
disabled=$(printf '%s' "$flags" | grep -o "'mcp_servers\.[A-Za-z0-9_-]*\.enabled=false'" | wc -l | tr -d ' ')
[ "$disabled" = "$configured" ] \
  || fail "$version: codex lists $configured MCP servers but the proof switched off $disabled"
pass "$version: listings prove the launch flags switch off plugins, apps, and all $configured configured MCP servers"
