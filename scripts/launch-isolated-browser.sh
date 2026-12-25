#!/usr/bin/env bash
# ============================================================================
# claudefxxk v4 — Isolated Fail-Closed Browser Launcher (macOS)
# Prevents cross-country IP splits (Cloudflare/hCaptcha/Stripe/OAuth) and
# browser fingerprint/extension hijacking without touching your daily browser.
#
# Key design lessons incorporated:
#   1. Hard pre-flight exit IP verification (exit 97 on mismatch/down).
#   2. Does NOT set --proxy-bypass-list="<-loopback>" (which breaks local CLI
#      OAuth callbacks http://localhost:<port>/callback and local MCP).
#   3. Disables QUIC and non-proxied WebRTC UDP.
#   4. Pins Preferences -> intl.accept_languages so macOS Chrome actually sends
#      the target Accept-Language / navigator.languages (macOS ignores --lang).
#   5. Auto-detects any installed proxy extension in the profile and passes
#      --disable-extensions so extensions can never override the locked proxy.
#   6. Clears saved session tabs on cold start while preserving cookies/login.
#
# Usage:
#   ./scripts/launch-isolated-browser.sh \
#     --port 7891 --expect-ip 203.0.113.10 --tz Australia/Sydney --lang en-AU \
#     --profile claude-isolated-profile --url https://claude.ai/cdn-cgi/trace
# ============================================================================

set -euo pipefail

PORT=""
EXPECT_IP=""
TZ_VAL=""
LANG_VAL="en-US"
PROFILE_NAME="claude-isolated-profile"
DEFAULT_URL="https://claude.ai/cdn-cgi/trace"

while [ $# -gt 0 ]; do
    case "$1" in
        --port)      PORT="$2"; shift 2 ;;
        --expect-ip) EXPECT_IP="$2"; shift 2 ;;
        --tz)        TZ_VAL="$2"; shift 2 ;;
        --lang)      LANG_VAL="$2"; shift 2 ;;
        --profile)   PROFILE_NAME="$2"; shift 2 ;;
        --url)       DEFAULT_URL="$2"; shift 2 ;;
        -h|--help)
            echo "Usage: $0 --port PORT [--expect-ip IP] [--tz TZ] [--lang LANG] [--profile NAME] [--url URL]"
            exit 0
            ;;
        *) break ;;
    esac
done

if [ -z "$PORT" ]; then
    echo "[isolated-browser] --port is required." >&2
    exit 2
fi

case "$LANG_VAL" in
    en-AU) ACCEPT_LANGS="en-AU,en" ;;
    en-US) ACCEPT_LANGS="en-US,en" ;;
    en-GB) ACCEPT_LANGS="en-GB,en" ;;
    ja-JP) ACCEPT_LANGS="ja-JP,ja,en" ;;
    zh-TW) ACCEPT_LANGS="zh-TW,zh,en" ;;
    *)     ACCEPT_LANGS="${LANG_VAL},en" ;;
esac

PROXY="http://127.0.0.1:${PORT}"
GOT=$(curl -fsS --noproxy '' -x "$PROXY" --max-time 6 https://api.ipify.org 2>/dev/null | tr -d '[:space:]' || true)
if [ -z "$GOT" ]; then
    echo "[isolated-browser] BLOCKED: proxy $PROXY unreachable." >&2
    exit 97
fi
if [ -n "$EXPECT_IP" ] && [ "$GOT" != "$EXPECT_IP" ]; then
    echo "[isolated-browser] BLOCKED: exit IP is '$GOT', expected '$EXPECT_IP'." >&2
    exit 97
fi

BROWSER=""
for app in \
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
    "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser" \
    "/Applications/Chromium.app/Contents/MacOS/Chromium"; do
    if [ -x "$app" ]; then
        BROWSER="$app"
        break
    fi
done
if [ -z "$BROWSER" ]; then
    echo "[isolated-browser] No Chrome/Brave/Chromium binary found in /Applications." >&2
    exit 98
fi

PROFILE="$HOME/.config/${PROFILE_NAME}"
mkdir -p "$PROFILE/Default"

# On cold start: drop saved tabs (keep cookies), pin intl.accept_languages
if ! pgrep -f "user-data-dir=${PROFILE}" >/dev/null 2>&1; then
    rm -rf "$PROFILE/Default/Sessions" "$PROFILE/Default/Current Session" \
           "$PROFILE/Default/Current Tabs" "$PROFILE/Default/Last Session" \
           "$PROFILE/Default/Last Tabs" 2>/dev/null || true
    python3 - "$PROFILE/Default/Preferences" "$ACCEPT_LANGS" << 'PYEOF'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1])
langs = sys.argv[2]
try:
    d = json.loads(p.read_text(encoding="utf-8")) if p.exists() else {}
except Exception:
    d = {}
d.setdefault("session", {})["restore_on_startup"] = 5
d.setdefault("profile", {})["exit_type"] = "Normal"
d["profile"]["exited_cleanly"] = True
intl = d.setdefault("intl", {})
intl["accept_languages"] = langs
intl["selected_languages"] = langs
p.write_text(json.dumps(d, ensure_ascii=False), encoding="utf-8")
PYEOF
fi

# Safety guard: if any extension with 'proxy' permission is present, disable extensions
EXTRA_FLAGS=()
HAS_PROXY_EXT=$(python3 - "$PROFILE" << 'PYEOF'
import json, pathlib, sys
prof = pathlib.Path(sys.argv[1]) / "Default"
found = []
for fn in ("Preferences", "Secure Preferences"):
    p = prof / fn
    if not p.exists():
        continue
    try:
        exts = json.loads(p.read_text(encoding="utf-8")).get("extensions", {}).get("settings", {})
        for eid, info in exts.items():
            if info.get("state", 1) != 1:
                continue
            m = info.get("manifest") or {}
            if "proxy" in set(m.get("permissions") or []):
                found.append(m.get("name") or eid)
    except Exception:
        pass
print(",".join(sorted(set(found))))
PYEOF
)
if [ -n "$HAS_PROXY_EXT" ]; then
    echo "[isolated-browser] Proxy extension detected (${HAS_PROXY_EXT}); forcing --disable-extensions." >&2
    EXTRA_FLAGS+=(--disable-extensions)
fi

URL="${1:-$DEFAULT_URL}"
[ $# -gt 0 ] && shift

echo "[isolated-browser] Launching locked profile=${PROFILE} ip=${GOT} tz=${TZ_VAL:-system} lang=${ACCEPT_LANGS} -> ${URL}"
if [ -n "$TZ_VAL" ]; then
    exec env TZ="$TZ_VAL" "$BROWSER" \
        --user-data-dir="$PROFILE" \
        --proxy-server="$PROXY" \
        --lang="$LANG_VAL" \
        --accept-lang="$ACCEPT_LANGS" \
        --no-first-run \
        --no-default-browser-check \
        --hide-crash-restore-bubble \
        --disable-quic \
        --force-webrtc-ip-handling-policy=disable_non_proxied_udp \
        "${EXTRA_FLAGS[@]}" \
        "$URL" "$@"
else
    exec "$BROWSER" \
        --user-data-dir="$PROFILE" \
        --proxy-server="$PROXY" \
        --lang="$LANG_VAL" \
        --accept-lang="$ACCEPT_LANGS" \
        --no-first-run \
        --no-default-browser-check \
        --hide-crash-restore-bubble \
        --disable-quic \
        --force-webrtc-ip-handling-policy=disable_non_proxied_udp \
        "${EXTRA_FLAGS[@]}" \
        "$URL" "$@"
fi
