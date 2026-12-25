#!/bin/sh
# Passive, zero-network Claude Code statusLine usage snapshotter.
# Captures official rate_limits from Claude Code stdin into:
#   ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/usage-snapshot.json
# Zero network requests, zero Keychain access, zero child CLI invocations.
# Any external menu-bar tool can read the JSON snapshot locally with zero ban risk.

payload=$(cat 2>/dev/null || true)
[ -z "$payload" ] && exit 0

case "$payload" in
  *rate_limits*)
    printf "%s" "$payload" | /usr/bin/python3 -c '
import json, os, pathlib, sys, time
try:
    raw = json.loads(sys.stdin.read())
except Exception:
    sys.exit(0)
rl = raw.get("rate_limits")
if not isinstance(rl, dict) or not rl:
    sys.exit(0)
now = time.time()
out = {
    "schema_version": 1,
    "source": "claude-statusline-passive",
    "updated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now)),
    "updated_at_epoch": now,
    "version": raw.get("version") or "",
    "model": {
        "id": (raw.get("model") or {}).get("id") if isinstance(raw.get("model"), dict) else None,
        "display_name": (raw.get("model") or {}).get("display_name") if isinstance(raw.get("model"), dict) else None,
    },
    "rate_limits": rl,
    "cost": {
        "total_cost_usd": (raw.get("cost") or {}).get("total_cost_usd") if isinstance(raw.get("cost"), dict) else None,
    },
    "context_window": {
        "used_percentage": (raw.get("context_window") or {}).get("used_percentage") if isinstance(raw.get("context_window"), dict) else None,
        "context_window_size": (raw.get("context_window") or {}).get("context_window_size") if isinstance(raw.get("context_window"), dict) else None,
    },
}
base = pathlib.Path(os.environ.get("CLAUDE_CONFIG_DIR") or (pathlib.Path.home() / ".claude")).expanduser()
dst = base / "usage-snapshot.json"
dst.parent.mkdir(parents=True, exist_ok=True)
tmp = dst.with_suffix(".json.tmp." + str(os.getpid()))
tmp.write_text(json.dumps(out, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
os.chmod(tmp, 0o600)
os.replace(tmp, dst)
' >/dev/null 2>&1 || true
    ;;
esac

# Optional: chain an existing statusLine script by setting CLAUDEFXXK_CHAIN_STATUSLINE
if [ -n "${CLAUDEFXXK_CHAIN_STATUSLINE:-}" ] && [ -x "${CLAUDEFXXK_CHAIN_STATUSLINE}" ]; then
  printf "%s" "$payload" | /bin/sh "${CLAUDEFXXK_CHAIN_STATUSLINE}" || true
fi
exit 0
