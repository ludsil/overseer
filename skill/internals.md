# Sub-fleet internals — how the facts were established (2026-08)

Provenance + re-verification recipes for upgrading this skill when vendors change things. All findings verified empirically against Claude Code CLI v2.1.231 and Codex CLI 0.147.0 on macOS.

## Credential storage (macOS)

- Default profile keychain item: service `Claude Code-credentials`.
- Custom `CLAUDE_CONFIG_DIR` profile: service `Claude Code-credentials-<first 8 hex of sha256 of the absolute dir path>`. Verify with `printf '%s' "$HOME/.claude-2" | shasum -a 256 | cut -c1-8` — the result matches the suffix of the item created by login.
- Item value is JSON: `{"claudeAiOauth": {"accessToken": ..., ...}}`.
- Linux/containers use `<config_dir>/.credentials.json` instead (per Anthropic docs).
- Re-verify after CLI major bumps: `security dump-keychain | grep -F 'Claude Code'` and compare against the sha256 derivation. If usage.sh starts failing at the keychain step, this scheme changed.

## Usage endpoint (what usage.sh depends on)

- `GET https://api.anthropic.com/api/oauth/usage` with headers `Authorization: Bearer <accessToken>` and `anthropic-beta: oauth-2025-04-20`. Same data as interactive `/usage`. Undocumented/internal — expect it can change without notice.
- Response: top-level `five_hour` / `seven_day` objects plus a `limits[]` array of `{kind: session|weekly_all|weekly_scoped, percent, severity: normal|warning|critical, resets_at, scope.model.display_name, is_active}`. usage.sh parses only `limits[]`. `is_active: true` marks the limit currently binding the account — the one that matters when deciding whether to launch.
- Failure modes seen: HTTP 401 = stale access token (any `claude -p` run on that profile refreshes it). If the schema shifts, curl it raw and adapt the parser.
- The beta header value may need bumping if Anthropic rotates the oauth beta version — check what the CLI sends (`strings` on the binary, or a proxy) or community tools (ccusage, claude-monitor ecosystem).

## Account identification per profile

- Claude: `<config_dir>/.claude.json` → `oauthAccount.emailAddress` / `organizationName` (for default profile the file is `~/.claude.json`).
- Codex: `$CODEX_HOME/auth.json` → decode the `tokens.id_token` JWT payload (base64url middle segment) → `email`, and plan under the `https://api.openai.com/auth` claim (`chatgpt_plan_type`).

## Isolation verification method

Fresh `CLAUDE_CONFIG_DIR` dir + `claude -p "Reply with exactly: OK" --model haiku` → `Not logged in · Please run /login` proves no credential leak from other profiles. A limit message (`You've hit your weekly limit`) proves routing reached the RIGHT account (quota state is per-account).

## Codex usage data (no endpoint, but local telemetry exists)

- Codex CLI writes a `rate_limits` block into session logs: `$CODEX_HOME/sessions/YYYY/MM/DD/rollout-*.jsonl`, inside `event_msg` payloads of `"type":"token_count"`. Shape: `{limit_id, primary:{used_percent, window_minutes, resets_at(epoch)}, secondary, credits, plan_type}`. Tail-scan the newest files for the last occurrence.
- It is a SNAPSHOT from the last codex run, not live — always label it with its age.
- No usage endpoint equivalent as of 2026-08. If OpenAI ships subscription usage APIs, mirror usage.sh and update SKILL.md rule 5. Docs to watch: learn.chatgpt.com (auth, config reference, environment variables pages).
- Second Codex account requires `cli_auth_credentials_store = "file"` in that home's `config.toml` BEFORE login (OS keychain mode is shared across CODEX_HOME dirs).
- `codex --profile` selects config profiles, NOT accounts.

## Ecosystem context

Official vendor positions worth re-checking when things change: Anthropic documents `CLAUDE_CONFIG_DIR` with side-by-side accounts as an explicit use case ([Claude Code environment variables](https://code.claude.com/docs/en/env-vars)); native profile management is tracked in [claude-code issue #27359](https://github.com/anthropics/claude-code/issues/27359). OpenAI documents `CODEX_HOME` as the root for Codex configuration and auth state ([Codex environment variables](https://learn.chatgpt.com/docs/config-file/environment-variables)).

## run-on.sh

Why: Overseer's "Make active" rewrites each profile dir's `.claude.json` (`oauthAccount.
emailAddress`) and swaps the Keychain item — so dir→account is only valid at the instant
it is read. A dispatch built from a minutes-old reading can land on a session-capped
pool while a fresh sub idles; and because `claude -p` exits
0 on a limit refusal (the refusal is the stdout), the failure was invisible to exit-code
checks. run-on.sh therefore (1) resolves email→dir from the per-dir config at exec time,
re-verifies, and execs in the same process; (2) content-scans the worker output for
refusal signatures (<600 bytes AND limit/login/billing regex, both apostrophe variants) → exit 42;
(3) never sets CLAUDE_CONFIG_DIR for the default dir (identity-fork hazard, 2026-08-16);
(4) @freshest picks lowest session %, ties by weekly_all, via the same OAuth usage
endpoint as usage.sh; (5) unsets API-key/token env vars for the worker (2026-12-03, below).

Verified: named-account resolution to the DEFAULT dir (env left unset, "OK");
refusal detection against a 100%-session sub (exit 42); @freshest picked the only fresh
sub and reported its live percentages. Re-verify after CLI upgrades by re-running those
three probes; the refusal regex is the piece most likely to rot if the CLI rewords its
limit messages.

## Env auth overrides subscription OAuth (2026-12-03)

Observed: `run-on.sh <account> -p … --model claude-opus-5`, launched from an
interactive shell that exported `ANTHROPIC_API_KEY`, produced stdout = the single line
`Credit balance is too low`, stderr = `claude.ai connectors are disabled because
ANTHROPIC_API_KEY or another auth source is set and takes precedence over your claude.ai
login`, and **exit 0** — the pre-fix refusal regex matched neither string, so the wrapper
reported success. Re-running the identical command under `env -u ANTHROPIC_API_KEY` worked.

Mechanism: the CLI's auth precedence puts environment credentials ABOVE the profile
dir's subscription OAuth. `CLAUDE_CONFIG_DIR` moves the profile but does nothing about
the env, so the whole multi-sub routing model is silently bypassed — the run bills (or
tries to bill) the API key, and the "Credit balance is too low" line is an auth-routing
failure, NOT a capacity signal. Vars that can do this, all present in the CLI bundle
(v2.1.335, grepped): `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`,
`CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_CUSTOM_HEADERS`, `ANTHROPIC_BASE_URL`,
`ANTHROPIC_BEDROCK_BASE_URL`, `ANTHROPIC_VERTEX_BASE_URL`, `AWS_BEARER_TOKEN_BEDROCK`,
`CLAUDE_CODE_USE_BEDROCK`, `CLAUDE_CODE_USE_VERTEX`. `apiKeyHelper` is the same hazard
one layer down (settings.json, not env) — it cannot be stripped by `env -u`, so
run-on.sh only WARNS when it sees one in the profile's settings.

Why it can stay hidden: an export in `~/.zshrc` is only sourced by INTERACTIVE shells.
An agent harness's non-interactive Bash does not inherit it, so agent-launched fleets
keep working while terminal-launched (or login-shell, `bash -lc`) workers — like the
Overseer app's "Refresh this profile" item — silently hit the API key instead.

Fixes: run-on.sh builds an `env -u …` prefix over the list above, names the variables it
stripped on stderr (never values), and warns on `apiKeyHelper`; the refusal regex now
also catches `Credit balance is too low`, invalid-API-key / `authentication_error` /
`invalid_grant`, expired-OAuth and `API Error: 4xx` → exit 42. usage.sh's printed refresh
hints and `overseer.5m.py`'s `bash -lc` menu item carry the same prefix.

Re-verify: `ANTHROPIC_API_KEY=sk-ant-dummy run-on.sh <account> -p "Reply with exactly:
OK" --model haiku` must print OK and exit 0; a stub `claude` on PATH echoing a refusal
line must give exit 42.

Recommended: don't export an API key globally. Keep it in a per-project `.env`/secret
manager, or scope it to the tools that need it (e.g. a `withkey() { ANTHROPIC_API_KEY=$(…)
"$@"; }` wrapper function). A global export also means every other claude.ai-login tool on
the machine silently loses its subscription session and its connectors.

## Codex stdin hang

`codex exec` launched from an agent harness's background Bash (stdin = open
non-TTY pipe) prints `Reading additional input from stdin...` and blocks
indefinitely before starting work. Reproduced live: a background worker sat
idle for minutes; its log's last line was exactly that string. Killing it and
relaunching the identical command with `< /dev/null` completed normally.
Same-session foreground runs and terminal runs (TTY stdin) never hit it —
which is why the recipe worked for weeks and then "randomly" hung: whether the
harness leaves the background-task stdin pipe open is not under our control.
Fix: unconditional `< /dev/null` in the recipe. Re-verify if codex ships a
`--no-stdin`/`--non-interactive` flag worth preferring.
