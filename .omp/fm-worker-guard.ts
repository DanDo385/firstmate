// Firstmate omp worker guard, loaded with -e by bin/fm-spawn.sh only for a ship
// or scout launched under config/omp-permission-mode worker; it lives outside
// .omp/extensions/ so omp never auto-discovers it. bin/fm-harness-permission-lib.sh
// owns the rest of that mode (approval mode, shell rules, tool list, MCP off).
//
// Two backstops the settings alone cannot express (verified, omp 19.8.9):
// 1. Never ask. Under --approval-mode write a few calls still resolve to a
//    prompt: omp's built-in critical-pattern list prompts even for a command
//    an allow rule admits (for example a commit message containing
//    "shutdown"), and a captain-level per-tool policy can prompt too. omp
//    emits tool_approval_requested to extensions before it draws a dialog, and
//    an answerable request answered here never reaches the screen, so every
//    such prompt is refused back to the model instead of parking the worker.
// 2. Keep file writes in scope. omp's write tier is not path-aware: write mode
//    approves the write and edit tools anywhere. Their target paths must lie
//    inside the working directory or one of the task directories named by
//    FM_OMP_WORKER_ROOTS (a JSON array), after resolving symlinks; otherwise
//    the call is blocked before omp's approval step.
import { realpathSync } from "node:fs";
import { homedir } from "node:os";
import * as path from "node:path";

// The real path of p, resolving symlinks through its nearest existing ancestor
// so a not-yet-created file is judged by where it would land.
function real(p: string): string {
  const rest: string[] = [];
  let cur = p;
  for (;;) {
    try {
      return path.join(realpathSync(cur), ...rest.reverse());
    } catch {}
    const up = path.dirname(cur);
    if (up === cur) return p;
    rest.push(path.basename(cur));
    cur = up;
  }
}

function roots(cwd: string): string[] {
  let extra: unknown = [];
  try {
    extra = JSON.parse(process.env.FM_OMP_WORKER_ROOTS || "[]");
  } catch {}
  const list = Array.isArray(extra) ? extra.filter((r) => typeof r === "string" && r !== "") : [];
  return [cwd, ...list].map((r) => real(path.resolve(r)));
}

// The edit tool takes one free-form input whose file headers are lines that
// start with "@@:open " at column zero; a literal source row equal to a header
// is escaped with a leading backslash, so it never matches here.
function targets(tool: string, input: any): unknown[] | undefined {
  if (tool === "write") return [input?.path];
  if (tool === "edit") {
    return String(input?.input ?? "").split("\n")
      .filter((line) => line.startsWith("@@:open "))
      .map((line) => line.slice("@@:open ".length).trim());
  }
  return undefined;
}

export default function (pi: any) {
  pi.on("tool_approval_requested", (event: any, ctx: any) => {
    if (event && event.answerable === true) ctx.resolveToolApproval(event.approvalId, "deny");
  });
  pi.on("tool_call", (event: any, ctx: any) => {
    const list = targets(event?.toolName, event?.input);
    if (list === undefined) return;
    const cwd = ctx?.cwd || process.cwd();
    const allowed = roots(cwd);
    if (list.length === 0) return { block: true, reason: "Firstmate worker guard: no target file named" };
    for (const t of list) {
      if (typeof t !== "string" || t === "") {
        return { block: true, reason: "Firstmate worker guard: no target file named" };
      }
      const abs = real(path.resolve(cwd, t.replace(/^~(?=$|\/)/, homedir())));
      if (!allowed.some((r) => abs === r || abs.startsWith(r + path.sep))) {
        return { block: true, reason: `Firstmate worker guard: ${t} is outside the worktree and the task directories` };
      }
    }
  });
}
