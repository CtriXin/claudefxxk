# Claude Isolation & Verification Checklist (v4)

> Distilled from real-world macOS operational lessons, official Anthropic documentation, and community audits. All examples use generic placeholders (`127.0.0.1:<PORT>`, `203.0.113.10`, `~/.claude-isolated`).

---

## 1. Domain & Protocol Surface (Why `IP-ASN` Alone Is Not Enough)

Route all of the following suffixes through your dedicated single-region proxy group (using `select` with **no `DIRECT` fallback** and **no cross-region `url-test`**):

| Domain / Suffix | Role | Why Easy to Miss |
|---|---|---|
| `claude.ai`, `api.anthropic.com`, `anthropic.com` | Core chat, API, console | Baseline |
| `claude.com`, `platform.claude.com`, `sso.claude.com`, `releases.claude.com` | Login, OAuth token exchange & refresh, updates | Missed if only matching `claude.ai` |
| **`claude.app`** | Official Anthropic domain (`160.79.104.10`) | Frequently omitted in older rule sets |
| `claudeusercontent.com`, `claudemcpcontent.com`, `clau.de` | Artifacts, MCP widgets, short links | Missed by basic rules |
| **`s-cdn.anthropic.com`** | Sift device fingerprint script (resolves via Google Cloud CDN) | **Not covered by `IP-ASN,399358`** — must match by domain |
| `downloads.claude.ai`, `assets.claude.ai` | Installers & static assets (Google IP) | **Not covered by `IP-ASN,399358`** |
| `browser-intake-us5-datadoghq.com`, `http-intake.logs.us5.datadoghq.com` | CLI / Desktop telemetry | Can be reduced with `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` |
| `challenges.cloudflare.com`, `hcaptcha.com`, `stripe.com`, `withpersona.com` | Captcha / billing / KYC | **Do not force globally in PAC if daily browser uses another region** — instead use an isolated browser profile (`launch-isolated-browser.sh`) where 100% of window traffic shares one exit |

### Protocol-Level Leak Controls
1. **QUIC / HTTP/3 (`UDP 443`)**: System proxies only capture TCP; browsers/Electron fall back to direct UDP 443. Block with proxy rule `AND,((NETWORK,UDP),(DST-PORT,443)),REJECT` and `--disable-quic`.
2. **IPv6 Dual-Stack Bypass**: Disable IPv6 on the proxy core (`ipv6: false`) or block outbound IPv6 on physical interfaces; verify both `curl -4` and `curl -6` against `https://claude.ai/cdn-cgi/trace`.
3. **WebRTC Non-Proxied UDP**: Launch isolated browser with `--force-webrtc-ip-handling-policy=disable_non_proxied_udp`.
4. **Separate Proxy Core from Daily Proxy**: Avoid sharing one proxy group with daily node switching; TUN reload / subscription refresh has a 1–2s gap where background processes may dial direct unless blocked by kernel `pf` or router firewall.

---

## 2. Hard-Won Local Isolation Lessons

1. **Isolate Official CLI with `CLAUDE_CONFIG_DIR` (Zero Symlinks)**:
   - Third-party wrappers or GUI apps that bundle an embedded `claude-code` runner often write directly to `~/.claude.json` even when routing to third-party models.
   - Setting `CLAUDE_CONFIG_DIR="$HOME/.claude-isolated"` with **real file copies (zero symlinks to `~/.claude`)** keeps official `userID`, OAuth credentials, Keychain slot, and telemetry completely separated.
2. **Block Auto-Opening the Default Browser (`BROWSER=/usr/bin/true`)**:
   - When OAuth expires, Claude Code auto-opens macOS's default browser (potentially Safari or your daily Chrome profile on another IP).
   - Exporting `BROWSER=/usr/bin/true` forces CLI to print the OAuth URL so you manually paste it into your locked `launch-isolated-browser.sh` window.
3. **Force Node `fetch` to Respect Proxy (`NODE_USE_ENV_PROXY=1`)**:
   - Ensures Node-based sub-requests obey `HTTP_PROXY`/`HTTPS_PROXY`.
4. **Do NOT Pass `--proxy-bypass-list="<-loopback>"` to Chrome**:
   - In Chromium, `<-loopback>` *forces* `localhost` / `127.0.0.1` through the proxy, breaking CLI OAuth callbacks (`http://localhost:<port>/callback`) and local MCP servers.
5. **macOS Chrome Ignores `--lang` for `Accept-Language`**:
   - Explicitly write `intl.accept_languages` into the isolated profile's `Default/Preferences` before cold launch (handled automatically by `scripts/launch-isolated-browser.sh`).
6. **Zero-Network Passive Quota Monitoring**:
   - Avoid third-party menu-bar apps that actively poll Anthropic OAuth endpoints or read Keychain credentials.
   - Instead, hook `templates/passive-usage-snapshot.sh` into `settings.json -> statusLine` so official CLI passively writes `rate_limits` to `${CLAUDE_CONFIG_DIR:-~/.claude}/usage-snapshot.json` with zero extra HTTP requests.

---

## 3. Pre-Login Verification & Fail-Closed Drill

```bash
# 1. Read-only audit (Keychain, env vars, Desktop ant-did, symlinks, IPv4/IPv6 trace)
./scripts/verify-claude-env.sh \
  --proxy http://127.0.0.1:<PORT> \
  --expect-ip <EXPECTED_EXIT_IP> \
  --expect-loc <COUNTRY_CODE>

# 2. Fail-closed drills (dead port -> exit 97, IP drift -> exit 97, direct 160.79.104.10 test)
./scripts/verify-claude-env.sh --drill
```

---

## 4. Operational Hygiene Boundaries

- Keep personal consumer subscriptions strictly inside official clients (`claude` CLI / isolated browser); never relay consumer OAuth into multi-account rotators or third-party proxy routers.
- For third-party harnesses or heavy automation, use Console API keys or cloud backends (AWS Bedrock / Vertex AI).
- Avoid Claude Desktop and mobile apps on roaming cellular networks if strict single-exit discipline matters (Desktop spawns multiple helper/updater processes and writes `ant-did`).
- Never chargeback a suspended subscription; follow the official export/appeal process if needed.
