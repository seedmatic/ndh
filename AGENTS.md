# Agentic delegation policy (ndh)

## Roles

- **Primary agent (`build`)** runs on `litellm@bioskop/agent` (local 30B Qwen3-Coder). Its job is to understand intent, reason, plan, and answer. Keep context focused on decisions.
- **`local-worker`** (subagent, same 30B model) handles concrete, well-scoped execution: reading files, searching code, running shell commands, gathering precise output, small edits. Returns concise results (file/line references, command output).
- **`local-small`** (subagent, 1.5B) handles only trivial formatting, renaming, one-line lookups.

## Routing rules

Delegate to a subagent whenever the task requires **precise, concrete output** that would bloat the primary context:

1. Reading or searching files to extract specific facts → `local-worker`.
2. Running shell commands whose output is needed → `local-worker`.
3. Multi-step exploration of the repo → `local-worker`.
4. Trivial formatting/renaming/lookup → `local-small`.
5. Reasoning, design, synthesis, answering, final edits that depend on the above → primary agent.

Do not do exploratory tool calls in the primary agent when a subagent can return a compact answer.

The primary agent may only launch `local-worker` and `local-small`.

## Cloud models

Cloud models (`opencode-go/*`) are opt-in and only for cases where local quality is insufficient. Do not route routine work to them.

## Shared worktree discipline

This repo uses the shared stack worktree model (see `shared-worktree` skill). Summary:

- One session writes at a time per worktree; reading takes nothing.
- A session does not write until the integration session has assigned it a branch AND given it the lead. Both, not either.
- A branch switch IS a lead transfer — announce it.
- `git add <paths>` explicitly — never `-A` or `.`.
- Check the branch before committing (`git rev-parse --abbrev-ref HEAD`).
- Trunk is `develop`; `main` only receives `--no-ff` merge-downs.
- Worktrees are external at `<repo>.d/<namespace>/<branch>` — never use `EnterWorktree`.

## Memory

Memory worktree is shared by every session; each session commits its explicit paths. Indexes stay shared.

## Network addressing (IP hardcoding rule)

The network catalog (`catalog.netplan`) is the single source of truth for every
IP the lab operates: segments, gateways, host reservations, tailnet VIPs.

- **Never hardcode a managed IP in `modules/`.** If a module needs an address,
derive it from `catalog.netplan` (via the flake output or the nix expressions in
`catalog/`). Duplicated literals drift and break the "no addressing hardcoded
twice" invariant.
- **Comments may keep an IP literal as an example**, but must state it is an
example and name its catalog source, e.g.
  `# example: 192.168.1.130 (bioskop-nixos, catalog.netplan.lan.reservations)`.
- **Technical constants** (QEMU SLIRP `10.0.2.2`, Tailscale DNS `100.100.100.100`)
  are acceptable only as named constants, not bare literals, and must be justified.
- **Unmanaged ranges** (e.g. `192.168.5.0/24` VM NAT) must either be added to the
catalog or documented as an explicit exception in the module.

See `docs/ip-hardcoding-remediation.adoc` for the audit and remediation plan.