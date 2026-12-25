
## 2026-11-22 — ing.sh busybox fixes, lolf.art deploy, secrets scanning

- **Outcome:** `ing.sh` shims `install(1)` for get.chezmoi.io on busybox (OpenWrt/slim Alpine), and removes the chezmoi binary after the final apply when `$HOME` has <1GB free. `make` publishes changed `ing.sh`/`abc.sh` to lolf.art (copy, commit, push). gitleaks pre-commit hook (`.githooks/`, enable with `make hooks`), `.gitleaks.toml` allowlists for 2 false positives (`.idea/` IDE state; claude-tail help text in fe9f55a), `AGENTS.md` (public repo rules), `.skills/secrets-scan/SKILL.md`.
- **Also:** `Makefile`, `AGENTS.md`, `PROGRESS.md` added to `.chezmoiignore`. Without that, chezmoi would deploy them into `$HOME`.
- **Verification:** Alpine container with `install` removed: chezmoi installed via the shim, cleanup removed it. `gitleaks git`/`gitleaks dir` both clean. Hook blocked a staged fake `ghp_` token (exit 1). It did NOT catch an AWS `...EXAMPLE...` key, which gitleaks allowlists by default.
- **Not run:** full ing.sh end-to-end on a real router.

## 2026-11-22 (cont.) — OpenWrt clone path, deploy pipeline

- **Outcome:** `ing.sh` on OpenWrt 25.12 (dropbear, apk, 22MB overlay) chooses how to clone. If the forwarded agent works with GitHub, it clones over ssh (`ssh -y`, `GIT_SSH_VARIANT=simple`). Otherwise it uses https, and if git has no `git-remote-https` it sets chezmoi `useBuiltinGit: true` instead of installing git-http. Also: chezmoi is moved into a dir on PATH, `id -un` replaces `whoami`, and PATH dedupe (`typeset -U` in zshrc).
- **`make`:** stamps `# modified:` on published scripts and pushes lolf.art. It then checks the live stamps and runs `wrangler deploy` if any script is stale. It's idempotent. AGENTS.md requires running it before ending a session.
- **Verification:** Alpine container with no https helper: plain git fails, builtin-git init+update OK. On vantr3k, `ssh -T git@github.com` and `git ls-remote` over the forwarded agent both work. `make` → `live ✓`.
- **Verified by Rob:** clean install on vantr3k via `curl -sL lolf.art/ing.sh | sh`.

## 2026-12-02 — prompt: survive hosts without CPU thermal zones
- Outcome: `__zp_cpu_tz_init` uses `thermal_zone*(N-/)`.
- Root cause: on Linux non-VM hosts with no `/sys/class/thermal/thermal_zone*`, the bare glob raised "no matches found". That aborted the rest of the sourced `.zshrc.prompt.zsh`, so `build_prompt` never registered and the default prompt showed. `-` is needed because the sysfs entries are symlinks; plain `/` would match nothing.
- Changed: `dot_zshrc.prompt.zsh.tmpl`.
- Verification: reproduced the abort in scratch; tested no-match (n=0, file continues) and a symlinked zone (detected); `zsh -n` on the rendered template (darwin render, so the thermal block itself was not rendered).

## 2026-12-11 — agent env over ssh (LC_CLAUDE_CODE → CLAUDE_CODE)

- Outcome: `create_dot_bash_profile` (create-only, never clobbers) maps `LC_CLAUDE_CODE` → `CLAUDE_CODE` and chains to `~/.profile`. `dot_zshenv` (not .zprofile — `ssh host 'cmd'` is non-login and skips it) does the same, then execs `bash -c "$ZSH_EXECUTION_STRING"` or `bash -l`; only for the sshd-spawned shell (login or -c) and only while CLAUDE_CODE is unset, so later zsh scripts stay zsh. Host-specific bits go in `~/.zshenv.local.zsh`. `.zshenv` ignored on darwin — the Mac's is hand-maintained.
- Root cause (passthrough): `AcceptEnv LANG LC_*` is a distro/vendor addition (Debian, macOS `100-macos.conf`), not OpenSSH default ("default is not to accept any environment variables"). OpenWrt 25.12 openssh-server ships none, so the router dropped LC_CLAUDE_CODE.
- Router 10.0.1.1: added `AcceptEnv LANG LC_*` to `/etc/ssh/sshd_config` (backup `.bak-acceptenv`), sshd restarted; conffile, survives sysupgrade. chonk (Debian 13) already accepts LC_*.
- Verification: chonk, throwaway ZDOTDIR — `zsh -c` and login+stdin land in bash with CLAUDE_CODE=1; zsh script and nested `zsh -c` after handoff stay zsh; LC unset stays zsh; quoting, exit status, `.zshenv.local.zsh` include OK. chezmoi create_ verified against temp dest (creates when missing, leaves existing).
- Follow-up: hosts whose login shell is bash get CLAUDE_CODE only on login (`.bash_profile`); `ssh host 'cmd'` there doesn't.
- chonk: repo `.zshenv` installed by hand (old one → `~/.zshenv.bak-20261211`, cargo line → `~/.zshenv.local.zsh`, now sourced before the handoff so agents keep PATH). Real `ssh chonk 'cmd'` with LC set → bash + cargo on PATH; without → zsh.
- Codex: `LC_CLAUDE_CODE = "1"` added to `~/.codex/config.toml` `[shell_environment_policy.set]` (backup `.bak-lcclaude`); TOML parses, not exercised in a live Codex session.
- ing.sh: new `_sshd_acceptenv` step (Linux, root/sudo, OpenSSH only): if `sshd -T` lacks `acceptenv LC_*`, writes `/etc/ssh/sshd_config.d/10-ing-acceptenv.conf` (or inserts before first `Match` when no Include), `sshd -t` (reverts on failure), HUPs the pidfile. Router: original sshd_config restored, step re-added it via drop-in, idempotent second run, new connection receives LC_CLAUDE_CODE, drop-in in `sysupgrade -l` (keep.d covers sshd_config.d/). chonk: no-op ✓.

## 2026-12-25: bootstrap scripts under `curl | sh`

- Outcome: `abc.sh` now runs under POSIX sh; both scripts survive an unset `HOME`; `ing.sh` fetches the chezmoi installer over https and gives the fresh zsh the terminal.
- Root cause: `abc.sh` was bash (`set -o pipefail`, `[[ ]]`, `<<<`) but gets piped to `sh`. Under dash it died on line 2 (`set: Illegal option -o pipefail`), so a GCE `startup-script: curl http://lolf.art/abc | sh` did nothing on every boot. Separately, `exec zsh -l` inherited the script pipe as stdin, so zsh ran what was left of the pipe and exited instead of opening a shell.
- Changed files: `dot_local/bin/abc.sh`, `dot_local/bin/ing.sh`.
- Verification: `shellcheck -s sh` (only the existing SC2086 info on `$GIT_SSH_COMMAND`), `dash -n` on both. `abc.sh` piped into dash with a sandbox `HOME`, twice: keys added once, editor block once, perms 700/600. `env -u HOME dash … --help` resolves `HOME` on macOS; the Linux passwd lookup was checked against a sample file only.
- Not verified: nothing was run on a real GCE boot, on Alpine/busybox, or through a full `ing.sh` run. Whether GCE's startup runner leaves `HOME` unset is from memory, not tested.
- Follow-up: not pushed and `make` not run, so lolf.art still serves the old scripts.
