#!/usr/bin/env bash
# ============================================================================
# claudefxxk v4 — Read-Only Environment Audit & Fail-Closed Drill
# Usage:
#   ./scripts/verify-claude-env.sh                      # read-only audit
#   ./scripts/verify-claude-env.sh --proxy http://127.0.0.1:7891 --expect-ip <IP> --expect-loc AU
#   ./scripts/verify-claude-env.sh --drill              # also runs fail-closed port/IP drift drills
# ============================================================================

set -uo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

PROXY_URL="${CLAUDE_VERIFY_PROXY:-${HTTPS_PROXY:-}}"
EXPECT_IP="${CLAUDE_EXPECTED_EXIT_IP:-}"
EXPECT_LOC="${CLAUDE_EXPECTED_LOC:-}"
GUARD_BIN="${CLAUDE_GUARD_BIN:-$HOME/bin/claude-guard}"
RUN_DRILL=0

while [ $# -gt 0 ]; do
    case "$1" in
        --proxy)      PROXY_URL="$2"; shift 2 ;;
        --expect-ip)  EXPECT_IP="$2"; shift 2 ;;
        --expect-loc) EXPECT_LOC="$2"; shift 2 ;;
        --guard)      GUARD_BIN="$2"; shift 2 ;;
        --drill)      RUN_DRILL=1; shift ;;
        -h|--help)
            echo "Usage: $0 [--proxy URL] [--expect-ip IP] [--expect-loc CC] [--guard PATH] [--drill]"
            exit 0
            ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

PASS=0
WARN=0
FAIL=0

ok()   { echo -e "  ${GREEN}[PASS]${NC} $*"; PASS=$((PASS + 1)); }
warn() { echo -e "  ${YELLOW}[WARN]${NC} $*"; WARN=$((WARN + 1)); }
fail() { echo -e "  ${RED}[FAIL]${NC} $*"; FAIL=$((FAIL + 1)); }

echo "========================================"
echo "claudefxxk v4 环境安全只读自检"
echo "========================================"

# 1. Keychain scan
echo ""
echo "[1] Keychain 残留扫描"
kc_hits=$(security dump-keychain 2>/dev/null | grep -iE '"svce"<blob>="[^"]*(claude|anthropic)' || true)
if [ -z "$kc_hits" ]; then
    ok "Keychain 中无 Claude/Anthropic 凭证残留"
else
    warn "Keychain 检测到现有条目（若为新号登录前请先清空）："
    echo "$kc_hits" | head -n 6 | sed 's/^/      /'
fi

# 2. Environment variable & Shell rc contamination
echo ""
echo "[2] 环境变量与 Shell rc 污染检查"
env_bad=$(env | grep -iE '^(ANTHROPIC_BASE_URL|ANTHROPIC_API_KEY|ANTHROPIC_AUTH_TOKEN|CLAUDE_CODE_OAUTH_TOKEN)=' || true)
if [ -z "$env_bad" ]; then
    ok "当前 Shell 无第三方中转/旧 API Key 环境变量"
else
    fail "当前 Shell 检测到高危覆盖变量（可能串通道）：$(echo "$env_bad" | cut -d= -f1 | tr '\n' ' ')"
fi

# 3. Desktop & hidden remnants
echo ""
echo "[3] Desktop 与隐藏残留检查"
remnants=()
for p in \
    "$HOME/Library/Application Support/Claude/ant-did" \
    "$HOME/Library/Application Support/Claude-3p" \
    "$HOME/Library/Caches/com.anthropic.claudefordesktop" \
    "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.anthropic.claude_browser_extension.json" \
    "$HOME/Library/Application Support/Microsoft Edge/NativeMessagingHosts/com.anthropic.claude_browser_extension.json"; do
    [ -e "$p" ] && remnants+=("$p")
done
if [ ${#remnants[@]} -eq 0 ]; then
    ok "无 ant-did / Claude-3p / Desktop 缓存 / NativeMessagingHosts 残留"
else
    warn "发现以下桌面/隐藏路径（如未用 Desktop 建议清理）："
    printf '      %s\n' "${remnants[@]}"
fi

# 4. CLAUDE_CONFIG_DIR zero-symlink check
echo ""
echo "[4] 隔离目录检查"
if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
    cdir="${CLAUDE_CONFIG_DIR/#\~/$HOME}"
    if [ -d "$cdir" ]; then
        slinks=$(find "$cdir" -maxdepth 1 -type l 2>/dev/null | wc -l | tr -d ' ')
        if [ "$slinks" = "0" ]; then
            ok "CLAUDE_CONFIG_DIR=$cdir 顶层零软链（与 ~/.claude 物理隔离）"
        else
            warn "CLAUDE_CONFIG_DIR=$cdir 顶层存在 $slinks 个软链，建议改实体拷贝"
        fi
    else
        warn "CLAUDE_CONFIG_DIR=$cdir 尚未创建"
    fi
else
    warn "未设置 CLAUDE_CONFIG_DIR（若同机运行第三方内置 Claude runner，建议启用独立目录）"
fi

# 5. Network / IPv4 / IPv6 / claude.app consistency
echo ""
echo "[5] 网络出口、IPv6 与 claude.app 一致性检查"
if [ -n "$PROXY_URL" ]; then
    for domain in "claude.ai" "claude.app"; do
        trace4=$(curl -4 -fsS --noproxy '' -x "$PROXY_URL" --max-time 6 "https://${domain}/cdn-cgi/trace" 2>/dev/null || true)
        ip4=$(printf '%s\n' "$trace4" | awk -F= '$1=="ip"{print $2}')
        loc4=$(printf '%s\n' "$trace4" | awk -F= '$1=="loc"{print $2}')
        if [ -n "$ip4" ]; then
            if [ -n "$EXPECT_IP" ] && [ "$ip4" != "$EXPECT_IP" ]; then
                fail "${domain} (IPv4 via proxy) IP=${ip4} != expected ${EXPECT_IP}"
            elif [ -n "$EXPECT_LOC" ] && [ "$loc4" != "$EXPECT_LOC" ]; then
                fail "${domain} (IPv4 via proxy) loc=${loc4} != expected ${EXPECT_LOC}"
            else
                ok "${domain} (IPv4 via proxy) ip=${ip4} loc=${loc4}"
            fi
        else
            fail "${domain} (IPv4 via proxy) 探测失败"
        fi
    done

    trace6=$(curl -6 -fsS --noproxy '' -x "$PROXY_URL" --max-time 5 "https://claude.ai/cdn-cgi/trace" 2>/dev/null || true)
    if [ -z "$trace6" ]; then
        ok "IPv6 经代理已禁/不可达（无本地 IPv6 泄露）"
    else
        ip6=$(printf '%s\n' "$trace6" | awk -F= '$1=="ip"{print $2}')
        loc6=$(printf '%s\n' "$trace6" | awk -F= '$1=="loc"{print $2}')
        if [ -n "$EXPECT_LOC" ] && [ "$loc6" != "$EXPECT_LOC" ]; then
            fail "claude.ai (IPv6) loc=${loc6} != ${EXPECT_LOC} (存在 IPv6 漂移)"
        else
            ok "claude.ai (IPv6) ip=${ip6} loc=${loc6}"
        fi
    fi
else
    warn "未指定 --proxy（可传 --proxy http://127.0.0.1:<PORT> 校验出口一致性）"
fi

# 6. Optional fail-closed drills
if [ "$RUN_DRILL" = "1" ]; then
    echo ""
    echo "[6] Fail-Closed 断线 & IP 漂移实战演练"
    if [ -x "$GUARD_BIN" ]; then
        rc=0
        CLAUDE_PROXY_PORT=19999 CLAUDE_CLASH_PORT=19999 "$GUARD_BIN" --guard-only >/dev/null 2>&1 || rc=$?
        if [ "$rc" = "97" ]; then
            ok "演练 A：代理端口关闭 → guard 返回 exit 97 拒启"
        else
            fail "演练 A：代理端口关闭应返回 97，实际返回 $rc"
        fi

        rc=0
        CLAUDE_EXPECTED_EXIT_IP="203.0.113.1" "$GUARD_BIN" --guard-only >/dev/null 2>&1 || rc=$?
        if [ "$rc" = "97" ]; then
            ok "演练 B：出口 IP 漂移 → guard 返回 exit 97 拒启"
        else
            fail "演练 B：出口 IP 漂移应返回 97，实际返回 $rc"
        fi
    else
        warn "未找到可执行 guard ($GUARD_BIN)，跳过 guard 演练（可先运行 ./scripts/setup-proxy.sh）"
    fi

    # Direct bypass test against Anthropic IP (expects timeout/failure if firewall/pf blocks direct)
    direct_code=$(curl -sS -o /dev/null -w '%{http_code}' --noproxy '*' --connect-timeout 3 --max-time 4 https://160.79.104.10/ 2>/dev/null || true)
    [ -z "$direct_code" ] && direct_code="000"
    if [ "$direct_code" = "000" ]; then
        ok "演练 C：绕过代理直打 160.79.104.10 → 000 物理阻断"
    else
        warn "演练 C：绕过代理直打 160.79.104.10 返回 HTTP $direct_code（本机无内核 pf / 路由黑名单拦截直连）"
    fi
fi

echo ""
echo "========================================"
echo -e "汇总: ${GREEN}PASS=${PASS}${NC}  ${YELLOW}WARN=${WARN}${NC}  ${RED}FAIL=${FAIL}${NC}"
echo "========================================"
[ "$FAIL" -eq 0 ]
