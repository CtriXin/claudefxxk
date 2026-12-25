# claudefxxk v4 — Claude Fingerprint Reset & Fail-Closed Isolation Toolkit

Reset local Claude Code CLI identity traces on macOS, paired with a **fail-closed proxy guard**, **isolated leak-resistant browser launcher**, **read-only audit & drill script**, and **zero-network passive quota hook**.

**[中文版 →](README.md)** · **[AI agents read →](AGENTS.md)** · **[Isolation & Verification Checklist →](docs/isolation-checklist.md)**

---

## What's New in v4

1. **Wildcard Keychain Wipe**: Dynamically enumerates `security dump-keychain` to remove hashed `Claude Code-credentials-*`, `Claude Code-write-check`, and `Claude Safe Storage` entries.
2. **Chrome 96+ `Network/Cookies` Fix + Chromium Family**: Cleans both `<profile>/Network/Cookies` and legacy `<profile>/Cookies` across Chrome, Edge, Brave, and Arc (including `claude.app` and companion domains).
3. **Hidden Desktop & Package Remnants**: Covers `ant-did`, `Claude-3p`, `~/Library/Services/Claude - *.workflow`, `NativeMessagingHosts`, LaunchAgents, global npm package/cache, Homebrew check, and `node`/`bun`/`Claude Helper` child processes.
4. **Dynamic Full Asset Backup (No Hardcoded Skill List)**: Backs up directly from `${CLAUDE_CONFIG_DIR:-~/.claude}` (`CLAUDE.md`, `RTK.md`, `keybindings.json`, all `skills/`, `agents/`, `commands/`, `hooks/`, `output-styles/`, `plugins/`, `read-once/`, `rm-guard/`), sanitizes both `settings.json` and `settings.local.json`, and extracts user-level `mcpServers` without identity fields.
5. **Zero-Symlink `CLAUDE_CONFIG_DIR` Isolation**: Prevents third-party apps with embedded `claude-code` runners from sharing `~/.claude.json` (`userID` / `machineID`) with your official subscription.
6. **Fail-Closed Proxy Guard (`scripts/setup-proxy.sh`)**: Replaces legacy direct fallback and plaintext `http://ip-api.com`. Exits with `97` on dead proxy, exit IP mismatch, or unreachable upstream; injects `BROWSER=/usr/bin/true`, `NODE_USE_ENV_PROXY=1`, explicit LAN `NO_PROXY`, and optional `TZ` / `LANG` / `CLAUDE_CONFIG_DIR` / `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`.
7. **Three New Utilities**:
   - [`scripts/verify-claude-env.sh`](scripts/verify-claude-env.sh): Read-only audit + `--drill` fail-closed tests.
   - [`scripts/launch-isolated-browser.sh`](scripts/launch-isolated-browser.sh): Locked single-exit Chrome/Brave profile (avoids the `--proxy-bypass-list="<-loopback>"` OAuth callback trap, pins `intl.accept_languages`, disables extensions if proxy extensions exist).
   - [`templates/passive-usage-snapshot.sh`](templates/passive-usage-snapshot.sh): Zero-network `statusLine` hook that passively saves official `rate_limits` to `usage-snapshot.json`.
8. **Safer Default Template**: `templates/settings.json` now defaults to `"defaultMode": "default"` without `skipDangerousModePermissionPrompt`.

---

## Quick Start

> **⚠️ Always run in native Terminal / iTerm2**, never inside a Claude or MMS session.

```bash
# 1. Back up all custom assets (sanitized)
./scripts/backup-missing-to-safe-zone.sh

# 2. Dry-run preview (prints commands without deleting anything)
DRY_RUN=1 ./scripts/claude-nuke-and-restore.sh

# 3. Real run (optional: pass CLAUDE_CONFIG_DIR="$HOME/.claude-isolated" for zero-symlink isolation)
./scripts/claude-nuke-and-restore.sh

# 4. Install fail-closed proxy guard
./scripts/setup-proxy.sh && source ~/.zshrc

# 5. Launch isolated browser for OAuth login & verify environment + fail-closed drills
./scripts/launch-isolated-browser.sh --port 7891 --expect-ip <YOUR_EXIT_IP> --tz Australia/Sydney --lang en-AU
./scripts/verify-claude-env.sh --proxy http://127.0.0.1:7891 --expect-ip <YOUR_EXIT_IP> --expect-loc AU --drill
```

---

## Disclaimer & License

For educational, debugging, and local environment isolation purposes only. No guarantee of bypassing platform risk controls. License: MIT.
