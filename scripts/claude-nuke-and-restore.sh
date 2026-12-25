#!/bin/bash
# ============================================================================
# claudefxxk — Claude 完全隔离 + 指纹重置脚本 v4
# 目标: 彻底清除旧设备/账号身份痕迹，按白名单恢复自定义资产
# v4 核心升级:
#   - Keychain 动态通配清理所有 Claude Code-credentials-* / Safe Storage / write-check
#   - Chrome 96+ Network/Cookies + 旧 Cookies 双路径，并覆盖 Edge / Brave / Arc
#   - 补全 Desktop 隐藏残留: ant-did, Claude-3p, Services workflows, NativeMessagingHosts
#   - 补全 CLI 包管理器清理: npm 全局 / npm cache / Homebrew claude
#   - 环境变量与 Shell rc 污染扫描 + 支持 CLAUDE_CONFIG_DIR 独立隔离目录（零软链）
#   - 补全 node/bun/IDE/Claude Helper/ShipIt/crashpad 子进程清理
#   - 白名单全量恢复 skills/agents/commands/hooks/output-styles/plugins/mcpServers
#   - 恢复默认模板改为 defaultMode: default（不再权限全开）
# ============================================================================

set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

TIMESTAMP=$(date +%Y%m%d-%H%M%S)
DRY_RUN=${DRY_RUN:-0}
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ "$DRY_RUN" = "1" ]; then
    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${BLUE}🔍 DRY-RUN 模式: 所有 destructive 命令只打印不执行${NC}"
    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
fi

dry() {
    if [ "$DRY_RUN" = "1" ]; then
        echo -e "${BLUE}[DRY-RUN]${NC} $*"
        return 0
    else
        "$@"
    fi
}

# ============================================================================
# 配置文件读取
# ============================================================================
CONFIG_FILE="${CLAUDEFXXK_CONFIG:-$HOME/.config/claudefxxk/config.sh}"
if [ -f "$CONFIG_FILE" ]; then
    echo -e "${BLUE}ℹ️  读取配置文件: $CONFIG_FILE${NC}"
    # shellcheck source=/dev/null
    source "$CONFIG_FILE"
fi

[ -z "${SCAN_ROOTS+x}" ]   && declare -a SCAN_ROOTS=()
[ -z "${CLEAN_ROOTS+x}" ]  && declare -a CLEAN_ROOTS=()
[ -z "${MCP_PROJECTS+x}" ] && declare -a MCP_PROJECTS=()

WARNINGS=()
warn() {
    local msg="$1"
    WARNINGS+=("$msg")
    echo -e "${YELLOW}⚠️  $msg${NC}"
}

# P0: $HOME 虚拟化检测 — 必须在系统原生 Terminal 运行
REAL_HOME=$(eval echo "~$(whoami)")
if [ "$HOME" != "$REAL_HOME" ]; then
    echo -e "${RED}❌ 错误: \$HOME 被虚拟化 ($HOME != $REAL_HOME)${NC}"
    echo -e "${YELLOW}   此脚本必须在原生 Terminal/iTerm2 中运行，禁止在 Claude/MMS 会话内运行。${NC}"
    exit 1
fi

: "${SAFE_ZONE:=$HOME/claude_safe_zone}"
TARGET_CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
TARGET_CLAUDE_JSON="$HOME/.claude.json"
if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
    TARGET_CLAUDE_JSON="${CLAUDE_CONFIG_DIR/#\~/$HOME}/.claude.json"
    TARGET_CLAUDE_DIR="${CLAUDE_CONFIG_DIR/#\~/$HOME}"
fi

MMS_EXISTS=false
CC_SWITCH_EXISTS=false
pgrep -x "mms" >/dev/null 2>&1 && MMS_EXISTS=true
[ -d "$HOME/.cc-switch" ] && CC_SWITCH_EXISTS=true

# ============================================================================
# 浏览器清理辅助函数（支持 Chrome 96+ Network/Cookies + Edge/Brave/Arc）
# ============================================================================
clear_chrome_site_storage_live() {
    local cleanup_result
    pgrep -x "Google Chrome" >/dev/null 2>&1 || return 1

    if [ "$DRY_RUN" = "1" ]; then
        echo -e "  ${BLUE}[DRY-RUN]${NC} Chrome 轻清理 claude.ai / claude.com / claude.app / console.anthropic.com / www.anthropic.com 的 Local/Session Storage"
        return 0
    fi

    command -v osascript >/dev/null 2>&1 || return 1
    cleanup_result=$(
        osascript 2>/dev/null <<'APPLESCRIPT'
set targetUrls to {"https://claude.ai", "https://claude.com", "https://console.anthropic.com", "https://www.anthropic.com"}
set createdWindow to false
set cleanupOk to true
tell application "Google Chrome"
    if (count of windows) = 0 then
        make new window
        set createdWindow to true
    end if
    repeat with targetUrl in targetUrls
        set cleanupTab to make new tab at end of tabs of front window with properties {URL:(contents of targetUrl)}
        repeat 40 times
            delay 0.25
            if (loading of cleanupTab is false) then exit repeat
        end repeat
        set jsResult to execute cleanupTab javascript "try { window.localStorage.clear(); window.sessionStorage.clear(); 'ok'; } catch (e) { 'fail'; }"
        if jsResult is not "ok" then set cleanupOk to false
        close cleanupTab
    end repeat
    if createdWindow and (count of tabs of front window) = 1 then
        close front window
    end if
end tell
if cleanupOk then
    return "ok"
else
    error "site storage cleanup incomplete"
end if
APPLESCRIPT
    ) || return 1
    [ "$cleanup_result" = "ok" ]
}

deep_clean_chromium_family() {
    local sqlite_available=false
    command -v sqlite3 >/dev/null 2>&1 && sqlite_available=true
    if [ "$sqlite_available" != true ]; then
        warn "未找到 sqlite3，将跳过 Cookie DB SQL 删除，仅清理 IndexedDB / Storage / NativeMessagingHosts"
    fi

    local base_dirs=(
        "$HOME/Library/Application Support/Google/Chrome"
        "$HOME/Library/Application Support/Microsoft Edge"
        "$HOME/Library/Application Support/BraveSoftware/Brave-Browser"
        "$HOME/Library/Application Support/Arc/User Data"
    )
    local cookie_sql="DELETE FROM cookies WHERE host_key LIKE '%claude.ai%' OR host_key LIKE '%claude.com%' OR host_key LIKE '%claude.app%' OR host_key LIKE '%anthropic.com%' OR host_key LIKE '%claudeusercontent.com%' OR host_key LIKE '%claudemcpcontent.com%' OR host_key LIKE '%clau.de%'; PRAGMA wal_checkpoint(TRUNCATE);"

    local base profile cookie_db
    for base in "${base_dirs[@]}"; do
        [ -d "$base" ] || continue
        echo "  → 扫描浏览器目录: $base"
        for profile in "$base/Default" "$base/Profile "*; do
            [ -d "$profile" ] || continue
            # IndexedDB
            if [ -d "$profile/IndexedDB" ]; then
                dry find "$profile/IndexedDB" -maxdepth 1 \
                    \( -name "*claude.ai*" -o -name "*claude.com*" -o -name "*claude.app*" -o -name "*anthropic.com*" \) \
                    -exec rm -rf {} + 2>/dev/null || true
            fi
            # Service Worker / Cache Storage / Local Storage hints (domain-scoped dirs when present)
            if [ -d "$profile/Service Worker/CacheStorage" ]; then
                dry find "$profile/Service Worker/CacheStorage" -maxdepth 2 -iname "*claude*" -o -iname "*anthropic*" 2>/dev/null | while IFS= read -r p; do
                    [ -n "$p" ] && dry rm -rf "$p" 2>/dev/null || true
                done
            fi
            # Chrome 96+ uses Network/Cookies; older uses Cookies — clean BOTH
            if [ "$sqlite_available" = true ]; then
                for cookie_db in "$profile/Network/Cookies" "$profile/Cookies"; do
                    if [ -f "$cookie_db" ]; then
                        dry sqlite3 "$cookie_db" "$cookie_sql" 2>/dev/null || true
                    fi
                done
            fi
        done
        # NativeMessagingHosts bridge
        dry rm -f "$base/NativeMessagingHosts/com.anthropic.claude_browser_extension.json" 2>/dev/null || true
        dry find "$base" -maxdepth 3 -name "com.anthropic.claude_browser_extension.json" -delete 2>/dev/null || true
    done

    echo -e "  ${YELLOW}ℹ️  提醒：浏览器长效标识 Cookie (anthropic-device-id / __ssid / ajs_anonymous_id / intercom-device-id) 最稳的隔离方式是为新号建立全新独立浏览器 Profile（见 scripts/launch-isolated-browser.sh）。Safari 用户请手动在 Safari 设置中移除 claude.ai / anthropic.com 站点数据。${NC}"
}

# ============================================================================
# Keychain 动态通配清理（覆盖带 8 位哈希后缀的全部条目）
# ============================================================================
wipe_claude_keychain_entries() {
    local services
    services=$(python3 - << 'PYEOF'
import re, subprocess
out = subprocess.run(["security", "dump-keychain"], capture_output=True, text=True).stdout
found = set()
for line in out.splitlines():
    m = re.search(r'"svce"<blob>="([^"]+)"', line)
    if m:
        svc = m.group(1)
        if re.search(r'claude|anthropic', svc, re.I):
            found.add(svc)
# Always include well-known names
found.update([
    "Claude Safe Storage",
    "Claude Code-credentials",
    "Claude Code-write-check",
    "claude-code",
    "claude-code-credentials",
])
for s in sorted(found):
    print(s)
PYEOF
    )

    local svc attempt
    while IFS= read -r svc; do
        [ -z "$svc" ] && continue
        if [ "$DRY_RUN" = "1" ]; then
            echo -e "  ${BLUE}[DRY-RUN]${NC} security delete-generic-password -s \"$svc\" (循环直至清空)"
        else
            for attempt in 1 2 3 4 5; do
                security delete-generic-password -s "$svc" >/dev/null 2>&1 || break
            done
        fi
    done <<< "$services"
}

# ============================================================================
# 确认启动
# ============================================================================
LATEST_BACKUP=$(ls -dt "$SAFE_ZONE"/backup-run-* 2>/dev/null | head -1 || true)

echo -e "${RED}"
echo "========================================"
echo "  claudefxxk — Claude 完全隔离 + 指纹重置 v4"
echo "========================================"
echo -e "${NC}"
echo "目标配置目录: $TARGET_CLAUDE_DIR"
echo "目标身份文件: $TARGET_CLAUDE_JSON"
echo ""
echo "前置要求:"
echo "  ✅ 如使用过 API Key，建议已在控制台吊销"
echo "  ✅ 项目 git repo 已提交/推送"
echo "  ✅ 已运行 ./scripts/backup-missing-to-safe-zone.sh"
echo ""
read -p "请输入 [ISOLATE] 开始（其他输入取消）: " CONFIRM
[ "$CONFIRM" != "ISOLATE" ] && echo "已取消" && exit 0

OLD_USERID=""
if [ -f "$TARGET_CLAUDE_JSON" ]; then
    OLD_USERID=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('userID',''))" "$TARGET_CLAUDE_JSON" 2>/dev/null || echo "")
fi

# ============================================================================
# 阶段 0: 前置确认、备份核验与环境变量污染扫描
# ============================================================================
echo ""
echo "========================================"
echo "阶段 0: 前置确认与环境变量污染扫描"
echo "========================================"

command -v python3 >/dev/null 2>&1 || { echo -e "${RED}❌ 缺少 python3${NC}"; exit 1; }
echo "  ✓ python3 可用"

echo ""
echo "[0.1] 备份核验..."
if [ -n "$LATEST_BACKUP" ]; then
    echo "  ✓ 最新备份: $(basename "$LATEST_BACKUP")"
    [ -f "$LATEST_BACKUP/CLAUDE.md" ] && echo "    ✓ CLAUDE.md"
    [ -d "$LATEST_BACKUP/skills-entity" ] && echo "    ✓ skills-entity/ ($(ls -1 "$LATEST_BACKUP/skills-entity" 2>/dev/null | wc -l | tr -d ' ') 项)"
    [ -d "$LATEST_BACKUP/hooks" ] && echo "    ✓ hooks/"
    [ -d "$LATEST_BACKUP/plugins" ] && echo "    ✓ plugins/"
    [ -d "$LATEST_BACKUP/agents" ] && echo "    ✓ agents/"
    [ -d "$LATEST_BACKUP/commands" ] && echo "    ✓ commands/"
    [ -f "$LATEST_BACKUP/settings-current-session-sanitized.json" ] && echo "    ✓ settings-current-session-sanitized.json"
    [ -f "$LATEST_BACKUP/user-mcp-servers.json" ] && echo "    ✓ user-mcp-servers.json"
    read -p "  确认使用此备份作为恢复源? [y/N]: " BACKUP_CONFIRM
    [ "$BACKUP_CONFIRM" != "y" ] && [ "$BACKUP_CONFIRM" != "Y" ] && exit 1
else
    if [ "$DRY_RUN" = "1" ]; then
        echo -e "  ${BLUE}[DRY-RUN]${NC} 未找到 backup-run-*，真实执行前请先运行 ./scripts/backup-missing-to-safe-zone.sh"
    else
        echo "  未找到 backup-run-*，自动执行备份..."
        "$SCRIPT_DIR/backup-missing-to-safe-zone.sh"
        LATEST_BACKUP=$(ls -dt "$SAFE_ZONE"/backup-run-* 2>/dev/null | head -1 || true)
        [ -z "$LATEST_BACKUP" ] && { echo -e "${RED}❌ 备份失败，退出${NC}"; exit 1; }
    fi
fi

echo ""
echo "[0.2] 扫描当前环境变量与 Shell rc 中的 Claude/Anthropic 污染..."
ENV_HITS=$(env | grep -iE '^(ANTHROPIC_|CLAUDE_)' || true)
if [ -n "$ENV_HITS" ]; then
    warn "当前 Shell 存在 ANTHROPIC_ / CLAUDE_ 环境变量（中转/旧 API Key 可能导致串号或假封号）："
    echo "$ENV_HITS" | sed 's/=.*$/=<redacted>/' | sed 's/^/    /'
else
    echo "  ✓ 当前环境变量干净"
fi

for rc in "$HOME/.zshrc" "$HOME/.zprofile" "$HOME/.bashrc"; do
    [ -f "$rc" ] || continue
    rc_hits=$(grep -nE 'ANTHROPIC_(BASE_URL|API_KEY|AUTH_TOKEN)|CLAUDE_CODE_OAUTH_TOKEN' "$rc" 2>/dev/null || true)
    if [ -n "$rc_hits" ]; then
        warn "$rc 中检测到敏感覆盖变量（建议手动审查清理）："
        echo "$rc_hits" | head -n 8 | sed 's/^/    /'
    fi
done

echo ""
echo "[0.3] 关键 repo git 状态检查..."
if [ ${#SCAN_ROOTS[@]} -eq 0 ]; then
    warn "SCAN_ROOTS 未配置，跳过 git dirty 检查"
fi
for repo in "${SCAN_ROOTS[@]}"; do
    [ -d "$repo/.git" ] || continue
    dcount=$(cd "$repo" && git status --short 2>/dev/null | wc -l | tr -d ' ')
    [ "$dcount" -gt 0 ] && warn "$repo 有 $dcount 个未提交修改"
done

# ============================================================================
# 阶段 1: 终止所有 Claude 相关进程（含 node/bun/Helper/ShipIt/crashpad）
# ============================================================================
echo ""
echo "========================================"
echo "阶段 1: 终止所有 Claude 进程"
echo "========================================"
read -p "确认已保存当前工作并终止所有 Claude / Desktop Helper / CLI 子进程? [y/N]: " KILL_OK
[ "$KILL_OK" != "y" ] && [ "$KILL_OK" != "Y" ] && exit 1

for desktop_pid in $(pgrep -x "Claude" 2>/dev/null | tr '\n' ' '); do
    [ -z "$desktop_pid" ] && continue
    dry pkill -9 -P "$desktop_pid" 2>/dev/null || true
done
dry pkill -9 -x "Claude" 2>/dev/null || true
dry pkill -9 -f "Claude Helper" 2>/dev/null || true
dry pkill -9 -f "com\.anthropic\.claudefordesktop" 2>/dev/null || true
dry pkill -9 -x "claude" 2>/dev/null || true
dry pkill -9 -x "claude-code" 2>/dev/null || true
dry pkill -9 -f "\.local/(bin|share)/claude" 2>/dev/null || true
dry pkill -9 -f "@anthropic-ai/claude-code" 2>/dev/null || true
dry pkill -9 -f "claude-code/dist" 2>/dev/null || true
echo "  ✓ 进程已终止"
[ "$DRY_RUN" != "1" ] && sleep 1

# ============================================================================
# 阶段 2: 核心身份文件与配置目录清理（支持 CLAUDE_CONFIG_DIR）
# ============================================================================
echo ""
echo "========================================"
echo "阶段 2: 核心身份文件与隔离目录"
echo "========================================"
dry rm -f "$HOME/.claude.json" "$HOME/.claude.json.backup" "$HOME/.claude.json.backup."* \
          "$HOME/.claude.json.bak"* "$HOME/.claude.json.tmp."* "$HOME/.claude.json."*.bak*

if [ "$TARGET_CLAUDE_DIR" != "$HOME/.claude" ]; then
    echo "  → 检测到自定义隔离目录 CLAUDE_CONFIG_DIR=$TARGET_CLAUDE_DIR"
    dry rm -f "$TARGET_CLAUDE_DIR/.claude.json"* "$TARGET_CLAUDE_DIR/.credentials.json"
    dry rm -rf "$TARGET_CLAUDE_DIR/backups" "$TARGET_CLAUDE_DIR/telemetry" "$TARGET_CLAUDE_DIR/cache" \
               "$TARGET_CLAUDE_DIR/state" "$TARGET_CLAUDE_DIR/statsig"* \
               "$TARGET_CLAUDE_DIR/mcp-needs-auth-cache.json" "$TARGET_CLAUDE_DIR/projects" \
               "$TARGET_CLAUDE_DIR/sessions" "$TARGET_CLAUDE_DIR/session-env"
else
    BACKUP_DIR="$SAFE_ZONE/backups/backup-$TIMESTAMP"
    dry mkdir -p "$BACKUP_DIR"
    [ -d "$HOME/.claude.bak" ] && dry mv "$HOME/.claude.bak" "$BACKUP_DIR/" && echo "  → .claude.bak 已移至 $BACKUP_DIR"
    dry rm -rf "$HOME/.claude"
fi

if [ "$CC_SWITCH_EXISTS" = true ]; then
    dry rm -rf "$HOME/.cc-switch/logs" "$HOME/.cc-switch/backups"
    dry rm -f "$HOME/.cc-switch/cc-switch.db" "$HOME/.cc-switch/cc-switch2.db"
    echo "  ✓ ~/.cc-switch 敏感数据已清除（保留配置与 skills）"
fi
echo "  ✓ 核心身份文件已清除"

# ============================================================================
# 阶段 3: Keychain 全量通配清理（含带哈希后缀的新版条目）
# ============================================================================
echo ""
echo "========================================"
echo "阶段 3: Keychain 全量通配凭证清理"
echo "========================================"
wipe_claude_keychain_entries
if [ "$DRY_RUN" != "1" ]; then
    KC_RESIDUE=$(security dump-keychain 2>/dev/null | grep -icE '"svce"<blob>="[^"]*(claude|anthropic)' || true)
    [ -z "$KC_RESIDUE" ] && KC_RESIDUE=0
    if [ "$KC_RESIDUE" -gt 0 ]; then
        echo -e "  ${RED}❌ Keychain 仍有 $KC_RESIDUE 条 Claude/Anthropic 残留！请在「钥匙串访问」中手动删净后再登录新号。${NC}"
        warn "Keychain 仍有 $KC_RESIDUE 条残留"
    else
        echo "  ✓ Keychain 已 100% 清零"
    fi
fi

# ============================================================================
# 可选阶段辅助函数
# ============================================================================
run_phase() {
    local num="$1" name="$2" desc="$3"
    echo ""
    echo "========================================"
    echo "阶段 $num: $name"
    echo "========================================"
    echo "  说明: $desc"
    read -p "  是否执行阶段 $num? [y/N]: " OK
    if [ "$OK" = "y" ] || [ "$OK" = "Y" ]; then
        return 0
    fi
    echo "  ⊘ 已跳过阶段 $num"
    return 1
}

# --- 4: Desktop App 数据与隐藏残留（ant-did / Claude-3p / Services / LaunchAgents）---
if run_phase "4" "Desktop App 数据与隐藏残留" "删除 Desktop 数据、ant-did、Claude-3p、Services workflow 与 LaunchAgents 残留（不删 App 本体）"; then
    dry rm -rf "$HOME/Library/Application Support/Claude"
    dry rm -rf "$HOME/Library/Application Support/Claude-3p"
    dry rm -rf "$HOME/Library/Caches/com.anthropic.claudefordesktop"*
    dry rm -rf "$HOME/Library/HTTPStorages/com.anthropic.claudefordesktop"
    dry rm -f "$HOME/Library/Preferences/com.anthropic.claudefordesktop.plist"
    dry rm -f "$HOME/Library/Preferences/ByHost/com.anthropic.claudefordesktop.ShipIt"*.plist
    dry rm -rf "$HOME/Library/Logs/Claude"
    dry rm -rf "$HOME/Library/Saved Application State/com.anthropic.claudefordesktop.savedState"
    dry rm -rf "$HOME/Library/WebKit/com.anthropic.claudefordesktop"
    dry rm -rf "$HOME/Library/Services/Claude - "*.workflow
    dry find "$HOME/Library/LaunchAgents" -maxdepth 1 \( -iname "*claude*" -o -iname "*anthropic*" \) -delete 2>/dev/null || true
    dry defaults delete com.anthropic.claudefordesktop 2>/dev/null || true
    # Read-only check for Containers / Group Containers
    for cdir in "$HOME/Library/Containers" "$HOME/Library/Group Containers"; do
        [ -d "$cdir" ] || continue
        chits=$(ls "$cdir" 2>/dev/null | grep -iE 'claude|anthropic' || true)
        [ -n "$chits" ] && warn "$cdir 发现潜在残留，请手动确认: $chits"
    done
    echo "  ✓ Desktop 数据与隐藏残留已清除"
fi

# --- 5: CLI 安装物与包管理器缓存 ---
if run_phase "5" "CLI 安装物与 npm/brew 缓存" "删除本地 CLI 二进制、缓存，并可选清理 npm 全局包与缓存"; then
    dry rm -f "$HOME/.local/bin/claude" "$HOME/.local/bin/claude.bak"*
    dry rm -rf "$HOME/.local/share/claude" "$HOME/.local/state/claude" "$HOME/.cache/claude"
    dry rm -rf "$HOME/Library/Caches/claude-cli-nodejs"
    if command -v npm >/dev/null 2>&1; then
        if npm ls -g --depth=0 2>/dev/null | grep -qi "@anthropic-ai/claude-code"; then
            dry npm uninstall -g @anthropic-ai/claude-code 2>/dev/null || true
        fi
        NPM_CACHE_DIR=$(npm config get cache 2>/dev/null || true)
        if [ -n "$NPM_CACHE_DIR" ] && [ -d "$NPM_CACHE_DIR" ]; then
            dry find "$NPM_CACHE_DIR" -iname "*claude*" -exec rm -rf {} + 2>/dev/null || true
        fi
    fi
    if command -v brew >/dev/null 2>&1 && brew list 2>/dev/null | grep -qi "^claude"; then
        warn "检测到 Homebrew 安装的 claude 相关包，请按需手动执行 brew uninstall"
    fi
    echo "  ✓ CLI 安装物与缓存已清除"
fi

# --- 6: IDE 扩展 ---
if run_phase "6" "IDE 扩展" "删除 VS Code / Zed 中的 Claude 扩展与日志（不动源码）"; then
    dry rm -rf "$HOME/.vscode/extensions/anthropic.claude-code-"*
    dry rm -rf "$HOME/Library/Application Support/Code/logs/"*/"window"*"/exthost/Anthropic.claude-code"
    dry rm -rf "$HOME/Library/Application Support/Code/CachedExtensionVSIXs/anthropic.claude-code-"*
    dry rm -rf "$HOME/Library/Application Support/Zed/external_agents/claude-code-acp"
    echo "  ✓ IDE 扩展已清除"
fi

# --- 7: 第三方网关与多工具登录态核查 ---
if run_phase "7" "第三方网关与多工具核查" "清理 MMS/MMC Claude 身份，并只读排查 OpenCode/Paseo/Droid/Orca/Magpie/内置 Runner"; then
    if [ -d "$HOME/.config/mms" ]; then
        for sd in "$HOME/.config/mms/claude-gateway/s"/* "$HOME/.config/mms/accounts/"*; do
            [ -d "$sd" ] || continue
            dry rm -rf "$sd/.claude" 2>/dev/null || true
            dry rm -f "$sd/.claude.json" 2>/dev/null || true
        done
        dry rm -f "$HOME/.config/mms/claude-gateway/.claude.json"
        dry rm -rf "$HOME/.config/mms/claude-gateway/.claude"
        dry rm -rf "$HOME/.config/mms/accounts-archived" "$HOME/.config/mms-backups" "$HOME/.mms/token_cache"
    fi
    if [ -d "$HOME/.config/mmc/accounts/default" ]; then
        dry rm -f "$HOME/.config/mmc/accounts/default/.claude.json"
        dry rm -rf "$HOME/.config/mmc/accounts/default/.claude"
    fi
    echo "  → 只读排查其他 AI 工具配置目录（绝不误删工具本身）："
    for tool_dir in "$HOME/.config/opencode" "$HOME/.paseo" "$HOME/.factory" "$HOME/.orca" "$HOME/.t3" "$HOME/.config/magpie"; do
        if [ -d "$tool_dir" ]; then
            echo "    • 检测到 $tool_dir — 请确保未绑定个人 Claude 订阅 OAuth；若某工具内置 claude-code runner 会写 ~/.claude.json，强烈建议为官方 CLI 启用独立 CLAUDE_CONFIG_DIR 隔离！"
        fi
    done
    echo "  ✓ 第三方工具排查完成"
fi

# --- 8: 浏览器数据（Chrome 96+ Network/Cookies + Edge/Brave/Arc）---
if run_phase "8" "浏览器数据（含 Chrome 96+ Network/Cookies）" "清理 Chromium 系浏览器中的 Claude/Anthropic 站点数据与 NativeMessagingHosts"; then
    if pgrep -x "Google Chrome" >/dev/null 2>&1; then
        clear_chrome_site_storage_live && echo "  ✓ 活跃 Chrome Local/Session Storage 已轻清" || warn "Chrome 自动化轻清未执行"
    fi
    read -p "  是否已安全退出 Chrome/Edge/Brave/Arc 并执行深度 Cookie/IndexedDB 清理? [y/N]: " DEEP_OK
    if [ "$DEEP_OK" = "y" ] || [ "$DEEP_OK" = "Y" ]; then
        if pgrep -x "Google Chrome" >/dev/null 2>&1; then
            warn "Chrome 仍在运行，跳过 Cookie DB 深度清理（请完全退出 Chrome 后重跑）"
        else
            deep_clean_chromium_family
            echo "  ✓ 浏览器深度清理完成"
        fi
    else
        echo "  ⊘ 已跳过浏览器深度清理（建议为新号使用 scripts/launch-isolated-browser.sh 创建全新独立 Profile）"
    fi
fi

# --- 9: /tmp ---
if run_phase "9" "/tmp 临时文件" "删除 /tmp 下 Claude 临时文件"; then
    dry find /tmp -maxdepth 1 \( -name "claude-*" -o -name "claude_*" \) -exec rm -rf {} + 2>/dev/null || true
    echo "  ✓ /tmp 已清理"
fi

# --- 10: 项目级 .claude/ 追踪数据 ---
if run_phase "10" "项目级 .claude/ 追踪数据" "清理 CLEAN_ROOTS 下项目的 sessions/transcripts/file-history"; then
    if [ ${#CLEAN_ROOTS[@]} -eq 0 ]; then
        warn "CLEAN_ROOTS 未配置，跳过项目级清理"
    else
        for base in "${CLEAN_ROOTS[@]}"; do
            [ -d "$base" ] || { warn "CLEAN_ROOTS 路径不存在: $base"; continue; }
            dry find "$base" -maxdepth 3 -path "*/.claude/sessions" -type d -exec rm -rf {} + 2>/dev/null || true
            dry find "$base" -maxdepth 3 -path "*/.claude/transcripts" -type d -exec rm -rf {} + 2>/dev/null || true
            dry find "$base" -maxdepth 3 -path "*/.claude/file-history" -type d -exec rm -rf {} + 2>/dev/null || true
            dry find "$base" -maxdepth 3 -name "history.jsonl" -path "*/.claude/*" -delete 2>/dev/null || true
        done
        echo "  ✓ 项目追踪数据已清理"
    fi
fi

# --- 11: Desktop App 本体 ---
if run_phase "11" "Desktop App 本体" "删除 /Applications/Claude.app 与 URL Handler（减少多进程暴露面）"; then
    dry rm -rf "/Applications/Claude.app" "$HOME/Applications/Claude Code URL Handler.app"
    echo "  ✓ Desktop App 本体已删除"
fi

# --- 12: shell history ---
if run_phase "12" "shell history" "按 best-effort 清理 .zsh_history / .bash_history 中的 claude 记录"; then
    dry cp "$HOME/.zsh_history" "$HOME/.zsh_history.backup-$TIMESTAMP" 2>/dev/null || true
    dry cp "$HOME/.bash_history" "$HOME/.bash_history.backup-$TIMESTAMP" 2>/dev/null || true
    if [ "$DRY_RUN" != "1" ]; then
        for hf in "$HOME/.zsh_history" "$HOME/.bash_history"; do
            [ -f "$hf" ] || continue
            if LC_ALL=C grep -iv "claude" "$hf" > "${hf}.tmp" 2>/dev/null; then
                mv "${hf}.tmp" "$hf"
            else
                rm -f "${hf}.tmp"
            fi
        done
    else
        echo -e "  ${BLUE}[DRY-RUN]${NC} 清理 .zsh_history / .bash_history 中的 claude 记录"
    fi
    echo "  ✓ history 已清理"
fi

# --- 13: .zshrc proxy marker ---
if run_phase "13" ".zshrc 旧 proxy marker" "移除 .zshrc 中的 claudefxxk proxy marker 块"; then
    if [ -f "$HOME/.zshrc" ]; then
        dry cp "$HOME/.zshrc" "$HOME/.zshrc.backup-$TIMESTAMP"
        if [ "$DRY_RUN" != "1" ]; then
            awk '
                /^# >>> claudefxxk proxy/ { skip=1; next }
                /^# <<< claudefxxk proxy/ { skip=0; next }
                skip { next }
                { print }
            ' "$HOME/.zshrc" > "$HOME/.zshrc.tmp" && mv "$HOME/.zshrc.tmp" "$HOME/.zshrc"
        else
            echo -e "  ${BLUE}[DRY-RUN]${NC} 移除 ~/.zshrc 中的 claudefxxk proxy marker 块"
        fi
    fi
    echo "  ✓ .zshrc marker 已清理"
fi

# --- 14: git config email ---
CURRENT_EMAIL=$(git config --global user.email 2>/dev/null | tr -cd '[:alnum:]@._-+' | head -c 100)
[ -z "$CURRENT_EMAIL" ] && CURRENT_EMAIL="未设置"
if run_phase "14" "git config email" "可选修改 git global user.email（注：也可通过 CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS=1 减少提示词暴露）"; then
    echo "  当前 global git email: $CURRENT_EMAIL"
    read -p "  新的 git user.email（回车保持不变）: " NEW_EMAIL
    if [ -n "$NEW_EMAIL" ] && [ "$NEW_EMAIL" != "n" ] && [ "$NEW_EMAIL" != "N" ]; then
        dry git config --global user.email "$NEW_EMAIL" && echo "  ✓ git email 已更新"
    else
        echo "  ⊘ 保持不变"
    fi
fi

# ============================================================================
# 阶段 15: 重新安装 CLI（可选）
# ============================================================================
echo ""
echo "========================================"
echo "阶段 15: 重新安装 Claude Code CLI"
echo "========================================"
echo "  1) npm install -g @anthropic-ai/claude-code"
echo "  2) 跳过（如使用官方原生安装器或已有独立二进制）"
read -p "选择 [1/2]（Enter=2）: " INSTALL
if [ "$INSTALL" = "1" ]; then
    dry npm install -g @anthropic-ai/claude-code || { echo -e "${RED}❌ npm install 失败${NC}"; exit 1; }
    echo "  ✓ 安装完成"
else
    echo "  ⊘ 跳过"
fi

# ============================================================================
# 阶段 16: 首次启动与新旧 userID 验证
# ============================================================================
echo ""
echo "========================================"
echo "阶段 16: 首次启动验证（推荐先配好 fail-closed 守卫与独立浏览器）"
echo "========================================"
[ -n "$OLD_USERID" ] && echo "  执行前 userID: ${OLD_USERID:0:16}..." || echo "  执行前 userID: 未记录"
echo ""
echo "建议先运行 ./scripts/setup-proxy.sh（fail-closed 守卫）和 ./scripts/verify-claude-env.sh，再新开窗口启动 claude 并把 OAuth 链接粘贴到独立浏览器完成登录。"
read -p "是否已完成首次登录验证并继续恢复资产? [y=继续 / s=暂不登录直接恢复资产 / N=退出]: " OAUTH_OK
if [ "$OAUTH_OK" != "y" ] && [ "$OAUTH_OK" != "Y" ] && [ "$OAUTH_OK" != "s" ] && [ "$OAUTH_OK" != "S" ]; then
    exit 1
fi

if [ "$DRY_RUN" != "1" ] && [ -f "$TARGET_CLAUDE_JSON" ]; then
    NEW_USERID=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('userID',''))" "$TARGET_CLAUDE_JSON" 2>/dev/null || echo "")
    if [ -n "$NEW_USERID" ]; then
        if [ -n "$OLD_USERID" ] && [ "$NEW_USERID" = "$OLD_USERID" ]; then
            warn "userID 未变化 (${NEW_USERID:0:16}...) — 可能存在残留未清净"
        else
            echo -e "  ${GREEN}✓ 检测到全新 userID: ${NEW_USERID:0:16}...${NC}"
        fi
    fi
fi

# ============================================================================
# 阶段 17: 白名单恢复自定义资产（支持零软链独立目录恢复）
# ============================================================================
echo ""
echo "========================================"
echo "阶段 17: 白名单恢复自定义资产 → $TARGET_CLAUDE_DIR"
echo "========================================"

ZERO_SYMLINK="0"
if [ "$TARGET_CLAUDE_DIR" != "$HOME/.claude" ]; then
    ZERO_SYMLINK="1"
    echo "  → 独立隔离目录模式：所有资产将使用实体拷贝（零软链，彻底不与 ~/.claude 共享）"
fi

dry mkdir -p "$TARGET_CLAUDE_DIR" "$TARGET_CLAUDE_DIR/skills" "$TARGET_CLAUDE_DIR/hooks" "$TARGET_CLAUDE_DIR/plugins"

if [ -n "$LATEST_BACKUP" ]; then
    for fname in CLAUDE.md RTK.md keybindings.json; do
        [ -f "$LATEST_BACKUP/$fname" ] && dry cp "$LATEST_BACKUP/$fname" "$TARGET_CLAUDE_DIR/$fname" && echo "  ✓ $fname"
    done

    for dname in agents commands hooks output-styles plugins read-once rm-guard; do
        if [ -d "$LATEST_BACKUP/$dname" ] && [ "$(ls -A "$LATEST_BACKUP/$dname" 2>/dev/null | wc -l | tr -d ' ')" -gt 0 ]; then
            dry mkdir -p "$TARGET_CLAUDE_DIR/$dname"
            dry cp -RL "$LATEST_BACKUP/$dname/"* "$TARGET_CLAUDE_DIR/$dname/" 2>/dev/null || true
            echo "  ✓ $dname/"
        fi
    done

    # Skills entities
    if [ -d "$LATEST_BACKUP/skills-entity" ] && [ "$(ls -A "$LATEST_BACKUP/skills-entity" 2>/dev/null | wc -l | tr -d ' ')" -gt 0 ]; then
        dry cp -RL "$LATEST_BACKUP/skills-entity/"* "$TARGET_CLAUDE_DIR/skills/" 2>/dev/null || true
        echo "  ✓ skills (实体目录)"
    fi

    # Skills symlinks (copy as real dirs in ZERO_SYMLINK mode, or recreate symlinks)
    if [ -f "$LATEST_BACKUP/skills.symlink-map.txt" ]; then
        while IFS= read -r line; do
            [[ "$line" =~ ^#.*$ ]] && continue
            [ -z "$line" ] && continue
            skill_name=$(echo "$line" | awk '{print $1}' | sed 's|/$||')
            target=$(echo "$line" | awk '{print $3}')
            [ -z "$skill_name" ] || [ -z "$target" ] && continue
            target="${target/#\~/$HOME}"
            [ ! -e "$target" ] && continue
            if [ "$ZERO_SYMLINK" = "1" ]; then
                [ ! -e "$TARGET_CLAUDE_DIR/skills/$skill_name" ] && dry cp -RL "$target" "$TARGET_CLAUDE_DIR/skills/$skill_name" 2>/dev/null || true
            else
                [ ! -e "$TARGET_CLAUDE_DIR/skills/$skill_name" ] && dry ln -s "$target" "$TARGET_CLAUDE_DIR/skills/$skill_name" 2>/dev/null || true
            fi
        done < "$LATEST_BACKUP/skills.symlink-map.txt"
        echo "  ✓ skills 映射已恢复 (ZERO_SYMLINK=$ZERO_SYMLINK)"
    fi

    # Executable permissions on restored hooks
    for f in "$TARGET_CLAUDE_DIR/hooks/"*.sh "$TARGET_CLAUDE_DIR/read-once/"*.sh; do
        [ -f "$f" ] && dry chmod +x "$f"
    done

    # Settings.json (sanitized backup first, safe default template fallback)
    if [ -f "$LATEST_BACKUP/settings-current-session-sanitized.json" ]; then
        dry cp "$LATEST_BACKUP/settings-current-session-sanitized.json" "$TARGET_CLAUDE_DIR/settings.json"
        echo "  ✓ settings.json (from sanitized backup)"
    elif [ -f "$SCRIPT_DIR/../templates/settings.json" ]; then
        dry cp "$SCRIPT_DIR/../templates/settings.json" "$TARGET_CLAUDE_DIR/settings.json"
        echo "  ✓ settings.json (from safe default template)"
    fi

    [ -f "$LATEST_BACKUP/settings.local.json" ] && dry cp "$LATEST_BACKUP/settings.local.json" "$TARGET_CLAUDE_DIR/settings.local.json" && echo "  ✓ settings.local.json"

    # Merge exported user-level mcpServers + repo MCP_PROJECTS into settings.json
    if [ "$DRY_RUN" != "1" ] && [ -f "$TARGET_CLAUDE_DIR/settings.json" ]; then
        for mcp_src in "$LATEST_BACKUP/user-mcp-servers.json" "$LATEST_BACKUP/repo-mcp/"*.mcp.json; do
            [ -f "$mcp_src" ] || continue
            python3 - "$mcp_src" "$TARGET_CLAUDE_DIR/settings.json" << 'MCPPY'
import json, sys
src, dst = sys.argv[1], sys.argv[2]
with open(src, "r", encoding="utf-8") as f:
    m = json.load(f)
with open(dst, "r", encoding="utf-8") as f:
    cfg = json.load(f)
servers = m.get("mcpServers") if isinstance(m, dict) else None
if isinstance(servers, dict) and servers:
    existing = cfg.get("mcpServers") or {}
    existing.update(servers)
    cfg["mcpServers"] = existing
    with open(dst, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print(f"  ✓ 已合并 MCP ({len(servers)} 项) <- {src}")
MCPPY
        done
    fi
else
    warn "无可用备份目录，仅写入安全默认 settings.json 模板"
    [ -f "$SCRIPT_DIR/../templates/settings.json" ] && dry cp "$SCRIPT_DIR/../templates/settings.json" "$TARGET_CLAUDE_DIR/settings.json"
fi

# ============================================================================
# 阶段 18: 最终自检提示
# ============================================================================
echo ""
echo "========================================"
echo -e "${GREEN}✅ claudefxxk v4 执行完成${NC}"
echo "========================================"
if [ ${#WARNINGS[@]} -gt 0 ]; then
    echo -e "${YELLOW}本次警告 (${#WARNINGS[@]} 条):${NC}"
    for w in "${WARNINGS[@]}"; do
        echo "  - $w"
    done
fi
echo ""
echo "推荐后续验证（只读）:"
echo "  ./scripts/verify-claude-env.sh"
echo "  ./scripts/verify-claude-env.sh --drill"
