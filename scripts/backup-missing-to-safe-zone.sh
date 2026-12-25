#!/bin/bash
# ============================================================================
# Safe Zone Asset Backup Script v4
# Upgrades over v3:
#   - Backs up directly from active Claude config dir (${CLAUDE_CONFIG_DIR:-~/.claude})
#     with fallback to ~/.claude.bak
#   - Dynamically backs up ALL custom assets (no hardcoded 9-skill allowlist):
#     CLAUDE.md, RTK.md, keybindings.json, skills/ (all entity dirs + symlink map),
#     agents/, commands/, hooks/, output-styles/, plugins/, read-once/, rm-guard/
#   - Sanitizes BOTH settings.json and settings.local.json (strips env/attribution)
#   - Extracts user-level mcpServers from .claude.json WITHOUT copying userID/OAuth
# ============================================================================

set -e

CONFIG_FILE="${CLAUDEFXXK_CONFIG:-$HOME/.config/claudefxxk/config.sh}"
if [ -f "$CONFIG_FILE" ]; then
    echo "ℹ️  读取配置文件: $CONFIG_FILE"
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
    echo "⚠️  $msg"
}

# P0: $HOME virtualization check
REAL_HOME=$(eval echo "~$(whoami)")
if [ "$HOME" != "$REAL_HOME" ]; then
    echo "❌ 错误: \$HOME 被虚拟化 ($HOME != $REAL_HOME)"
    echo "   此脚本必须在系统原生 Terminal/iTerm2 运行，不能在 Claude/MMS session 内执行。"
    exit 1
fi

command -v python3 >/dev/null 2>&1 || { echo "❌ 缺少 python3"; exit 1; }

: "${SAFE_ZONE:=$HOME/claude_safe_zone}"
ACTIVE_CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
ACTIVE_CLAUDE_JSON="$HOME/.claude.json"
if [ -n "${CLAUDE_CONFIG_DIR:-}" ] && [ -f "$CLAUDE_CONFIG_DIR/.claude.json" ]; then
    ACTIVE_CLAUDE_JSON="$CLAUDE_CONFIG_DIR/.claude.json"
fi
FALLBACK_BAK="$HOME/.claude.bak"

# Choose primary source dir (active first, fallback .claude.bak)
SOURCE_DIR="$ACTIVE_CLAUDE_DIR"
if [ ! -d "$SOURCE_DIR" ] && [ -d "$FALLBACK_BAK" ]; then
    SOURCE_DIR="$FALLBACK_BAK"
fi

TIMESTAMP=$(date +%Y%m%d-%H%M%S)
OUTPUT_DIR="$SAFE_ZONE/backup-run-$TIMESTAMP"
mkdir -p "$OUTPUT_DIR"

echo "========================================"
echo "Safe Zone 资产完整备份脚本 v4"
echo "========================================"
echo "主配置源: $SOURCE_DIR"
echo "输出目录: $OUTPUT_DIR"
echo ""

# ----------------------------------------------------------------------------
# Pre-check: git status for configured SCAN_ROOTS
# ----------------------------------------------------------------------------
echo "[PRE-CHECK] repo git 状态..."
if [ ${#SCAN_ROOTS[@]} -eq 0 ]; then
    warn "SCAN_ROOTS 未配置，跳过 git dirty 检查"
fi
DIRTY_COUNT=0
for repo in "${SCAN_ROOTS[@]}"; do
    [ -d "$repo/.git" ] || continue
    dcount=$(cd "$repo" && git status --short 2>/dev/null | wc -l | tr -d ' ')
    if [ "$dcount" -gt 0 ]; then
        warn "$repo 有 $dcount 个未提交修改"
        DIRTY_COUNT=$((DIRTY_COUNT + dcount))
    fi
done
if [ "$DIRTY_COUNT" -gt 0 ]; then
    echo "  共检测到 $DIRTY_COUNT 个未提交修改。建议先 commit/push。"
    read -p "  仍要继续备份? [y/N]: " CONTINUE
    [ "$CONTINUE" != "y" ] && [ "$CONTINUE" != "Y" ] && exit 1
else
    echo "  ✓ 所有已配置 repo git 干净"
fi

echo ""

# Helper: copy file from active dir or fallback
copy_file_asset() {
    local rel="$1"
    local dst_name="$2"
    if [ -f "$SOURCE_DIR/$rel" ]; then
        cp -L "$SOURCE_DIR/$rel" "$OUTPUT_DIR/$dst_name"
        echo "  ✓ $dst_name (from $SOURCE_DIR/$rel)"
    elif [ -f "$FALLBACK_BAK/$rel" ]; then
        cp -L "$FALLBACK_BAK/$rel" "$OUTPUT_DIR/$dst_name"
        echo "  ✓ $dst_name (from fallback $FALLBACK_BAK/$rel)"
    else
        echo "  ⊘ $dst_name (未找到，跳过)"
    fi
}

# Helper: copy directory asset dynamically (resolving top-level symlinks safely if needed)
copy_dir_asset() {
    local rel="$1"
    local dst_name="$2"
    local src=""
    if [ -d "$SOURCE_DIR/$rel" ]; then
        src="$SOURCE_DIR/$rel"
    elif [ -d "$FALLBACK_BAK/$rel" ]; then
        src="$FALLBACK_BAK/$rel"
    fi
    if [ -n "$src" ] && [ "$(ls -A "$src" 2>/dev/null | wc -l | tr -d ' ')" -gt 0 ]; then
        cp -R "$src" "$OUTPUT_DIR/$dst_name"
        echo "  ✓ $dst_name/ (from $src)"
    else
        echo "  ⊘ $dst_name/ (空或不存在，跳过)"
    fi
}

# Helper: sanitize a settings JSON file (strip env / attribution / proxy secrets)
sanitize_settings_json() {
    local src="$1"
    local dst="$2"
    python3 - "$src" "$dst" << 'PYEOF'
import json, sys
src, dst = sys.argv[1], sys.argv[2]
with open(src, "r", encoding="utf-8") as f:
    data = json.load(f)
# Strip env (may contain tokens/relays) and attribution (may carry old email/user markers)
data.pop("env", None)
data.pop("attribution", None)
with open(dst, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
    f.write("\n")
PYEOF
}

# ----------------------------------------------------------------------------
# P0: Core single-file custom assets
# ----------------------------------------------------------------------------
echo "[P0] 核心规则与配置文档..."
copy_file_asset "CLAUDE.md" "CLAUDE.md"
copy_file_asset "RTK.md" "RTK.md"
copy_file_asset "keybindings.json" "keybindings.json"

# ----------------------------------------------------------------------------
# P0: Dynamic backup of ALL skills (entities + symlink map, no hardcoded list)
# ----------------------------------------------------------------------------
echo "[P0] 动态全量备份 skills（所有实体目录 + symlink 映射）..."
mkdir -p "$OUTPUT_DIR/skills-entity"
SYMLINK_MAP="$OUTPUT_DIR/skills.symlink-map.txt"
echo "# skills symlink map — $TIMESTAMP (source: $SOURCE_DIR/skills)" > "$SYMLINK_MAP"

BACKED_ENTITIES=0
BACKED_LINKS=0
SKILLS_SRC=""
if [ -d "$SOURCE_DIR/skills" ]; then
    SKILLS_SRC="$SOURCE_DIR/skills"
elif [ -d "$FALLBACK_BAK/skills" ]; then
    SKILLS_SRC="$FALLBACK_BAK/skills"
fi

if [ -n "$SKILLS_SRC" ]; then
    for item in "$SKILLS_SRC"/*; do
        [ -e "$item" ] || [ -L "$item" ] || continue
        base=$(basename "$item")
        if [ -L "$item" ]; then
            target=$(readlink "$item")
            echo "$base -> $target" >> "$SYMLINK_MAP"
            BACKED_LINKS=$((BACKED_LINKS + 1))
        elif [ -d "$item" ]; then
            cp -R "$item" "$OUTPUT_DIR/skills-entity/"
            BACKED_ENTITIES=$((BACKED_ENTITIES + 1))
        elif [ -f "$item" ]; then
            cp "$item" "$OUTPUT_DIR/skills-entity/"
            BACKED_ENTITIES=$((BACKED_ENTITIES + 1))
        fi
    done
fi
echo "  ✓ 实体 skills: $BACKED_ENTITIES 个 | symlink 映射: $BACKED_LINKS 条"

# ----------------------------------------------------------------------------
# P0: All remaining custom subdirectories (agents/commands/hooks/output-styles/plugins/etc.)
# ----------------------------------------------------------------------------
echo "[P0] 备份 agents / commands / hooks / output-styles / plugins..."
copy_dir_asset "agents" "agents"
copy_dir_asset "commands" "commands"
copy_dir_asset "hooks" "hooks"
copy_dir_asset "output-styles" "output-styles"
copy_dir_asset "plugins" "plugins"
copy_dir_asset "read-once" "read-once"
copy_dir_asset "rm-guard" "rm-guard"

# Optional third-party skills mirrors
if [ -d "$HOME/.cc-switch/skills" ]; then
    cp -R "$HOME/.cc-switch/skills" "$OUTPUT_DIR/cc-switch-skills"
    echo "  ✓ cc-switch-skills/"
fi
if [ -d "$HOME/.agents/skills" ]; then
    cp -R "$HOME/.agents/skills" "$OUTPUT_DIR/agents-skills"
    echo "  ✓ agents-skills/"
fi

# ----------------------------------------------------------------------------
# P1: Sanitized settings.json & settings.local.json
# ----------------------------------------------------------------------------
echo "[P1] 脱敏备份 settings.json 与 settings.local.json..."
SETTINGS_SRC=""
if [ -f "$SOURCE_DIR/settings.json" ]; then
    SETTINGS_SRC="$SOURCE_DIR/settings.json"
elif [ -f "$FALLBACK_BAK/settings.json" ]; then
    SETTINGS_SRC="$FALLBACK_BAK/settings.json"
fi
if [ -n "$SETTINGS_SRC" ]; then
    sanitize_settings_json "$SETTINGS_SRC" "$OUTPUT_DIR/settings-current-session-sanitized.json"
    echo "  ✓ settings-current-session-sanitized.json (已剔除 env + attribution)"
else
    echo "  ⊘ settings.json 未找到"
fi

SETTINGS_LOCAL_SRC=""
if [ -f "$SOURCE_DIR/settings.local.json" ]; then
    SETTINGS_LOCAL_SRC="$SOURCE_DIR/settings.local.json"
elif [ -f "$FALLBACK_BAK/settings.local.json" ]; then
    SETTINGS_LOCAL_SRC="$FALLBACK_BAK/settings.local.json"
elif [ -f "$FALLBACK_BAK/.claude/settings.local.json" ]; then
    SETTINGS_LOCAL_SRC="$FALLBACK_BAK/.claude/settings.local.json"
fi
if [ -n "$SETTINGS_LOCAL_SRC" ]; then
    sanitize_settings_json "$SETTINGS_LOCAL_SRC" "$OUTPUT_DIR/settings.local.json"
    echo "  ✓ settings.local.json (已剔除 env + attribution)"
else
    echo "  ⊘ settings.local.json 未找到"
fi

# ----------------------------------------------------------------------------
# P1: Export user-level mcpServers ONLY from .claude.json (zero identity fields)
# ----------------------------------------------------------------------------
echo "[P1] 单独提取用户级 mcpServers（绝不复制 userID / oauthAccount）..."
if [ -f "$ACTIVE_CLAUDE_JSON" ]; then
    python3 - "$ACTIVE_CLAUDE_JSON" "$OUTPUT_DIR/user-mcp-servers.json" << 'PYEOF'
import json, sys
src, dst = sys.argv[1], sys.argv[2]
try:
    with open(src, "r", encoding="utf-8") as f:
        data = json.load(f)
except Exception as exc:
    print(f"  ⚠ 读取 {src} 失败: {exc}")
    sys.exit(0)
servers = data.get("mcpServers")
if isinstance(servers, dict) and servers:
    with open(dst, "w", encoding="utf-8") as f:
        json.dump({"mcpServers": servers}, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print(f"  ✓ user-mcp-servers.json (已提取 {len(servers)} 个 MCP server，零身份字段)")
else:
    print("  ⊘ .claude.json 中无用户级 mcpServers")
PYEOF
else
    echo "  ⊘ $ACTIVE_CLAUDE_JSON 不存在"
fi

# ----------------------------------------------------------------------------
# P1: Repo-level mcp.json (configured MCP_PROJECTS)
# ----------------------------------------------------------------------------
echo "[P1] repo 级 mcp.json..."
mkdir -p "$OUTPUT_DIR/repo-mcp"
MCP_COUNT=0
for proj in "${MCP_PROJECTS[@]}"; do
    [ -d "$proj" ] || { warn "MCP_PROJECTS 路径不存在: $proj"; continue; }
    mcpfile="$proj/mcp.json"
    if [ -f "$mcpfile" ]; then
        bname=$(basename "$proj")
        cp "$mcpfile" "$OUTPUT_DIR/repo-mcp/${bname}.mcp.json"
        echo "  ✓ ${bname}.mcp.json"
        MCP_COUNT=$((MCP_COUNT + 1))
    fi
done
[ "$MCP_COUNT" -eq 0 ] && echo "  ⊘ 无 repo mcp.json"

# ----------------------------------------------------------------------------
# P2: Manifest
# ----------------------------------------------------------------------------
echo ""
echo "[P2] 生成 manifest..."
cat > "$OUTPUT_DIR/backup-manifest.txt" << EOF
备份时间: $TIMESTAMP
主配置源: $SOURCE_DIR
输出目录: $OUTPUT_DIR
脚本版本: backup-missing-to-safe-zone.sh v4

包含内容:
EOF
find "$OUTPUT_DIR" -mindepth 1 -maxdepth 2 | sort >> "$OUTPUT_DIR/backup-manifest.txt"
echo "  ✓ manifest: $OUTPUT_DIR/backup-manifest.txt"

echo ""
echo "========================================"
echo "备份完成: $OUTPUT_DIR"
echo "========================================"
echo "建议下一步:"
echo "  1. DRY_RUN=1 ./scripts/claude-nuke-and-restore.sh"
echo "  2. ./scripts/claude-nuke-and-restore.sh"
