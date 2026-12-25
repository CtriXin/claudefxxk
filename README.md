# claudefxxk v4 — Claude 指纹重置与 Fail-Closed 隔离工具箱

让 Claude Code CLI 不认识这台电脑，并提供可验证的 **Fail-Closed 代理守卫**、**独立防泄露浏览器**、**只读环境自检与断线演练**以及**零联网被动额度钩子**。

**[English Version →](README.en.md)** · **[AI Agent 请读 →](AGENTS.md)** · **[完整隔离与验证清单 →](docs/isolation-checklist.md)**

---

## v4 重大升级亮点（相比 v3）

1. **Keychain 动态通配清零**：不再只删写死服务名，自动解析 `security dump-keychain` 删净所有带 8 位哈希后缀的 `Claude Code-credentials-*`、`Claude Code-write-check`、`Claude Safe Storage`。
2. **Chrome 96+ `Network/Cookies` 修复 + 多浏览器覆盖**：同时清理 `<profile>/Network/Cookies` 与旧 `<profile>/Cookies`，覆盖 Chrome / Edge / Brave / Arc，含 `claude.app` 等完整域名集合。
3. **补全隐藏残留**：显式纳入 Desktop `ant-did`、`Claude-3p`、`~/Library/Services/Claude - *.workflow`、`NativeMessagingHosts`、LaunchAgents、npm 全局包与缓存、Homebrew 检查，以及 `node`/`bun`/`Claude Helper` 子进程清理。
4. **全量动态备份（告别 9 个写死 skill）**：直接从当前活跃目录（`${CLAUDE_CONFIG_DIR:-~/.claude}`）完整备份 `CLAUDE.md`、`RTK.md`、`keybindings.json`、全部 `skills/`、`agents/`、`commands/`、`hooks/`、`output-styles/`、`plugins/`、`read-once/`、`rm-guard/`；对 `settings.json` 与 `settings.local.json` **双脱敏**；单独提取用户级 `mcpServers`（零身份字段）。
5. **独立零软链隔离模式（`CLAUDE_CONFIG_DIR`）**：防止后台运行的其他内置 `claude-code` runner 工具写入 `~/.claude.json` 导致与官方订阅共享 `userID` / `machineID`。
6. **Fail-Closed 代理守卫（`setup-proxy.sh` v4）**：彻底移除旧版「找不到代理就直连」与明文 `http://ip-api.com`；端口不通、出口 IP 不匹配或上游不可达直接 **`exit 97` 拒启**；自动注入 `BROWSER=/usr/bin/true`（防 OAuth 误弹默认浏览器）、`NODE_USE_ENV_PROXY=1`、显式内网 `NO_PROXY`、可选 `TZ`/`LANG`/`CLAUDE_CONFIG_DIR`/`CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`。
7. **新增 3 件实战利器**：
   - [`scripts/verify-claude-env.sh`](scripts/verify-claude-env.sh)：只读全量审计 + `--drill` 断口/漂移/直连实战演练；
   - [`scripts/launch-isolated-browser.sh`](scripts/launch-isolated-browser.sh)：独立 Profile 防泄露专车浏览器（已避开 `--proxy-bypass-list="<-loopback>"` 破坏 OAuth 回调暗坑，自动写 `intl.accept_languages`、检测代理扩展自动 `--disable-extensions`）；
   - [`templates/passive-usage-snapshot.sh`](templates/passive-usage-snapshot.sh)：零联网纯被动 `statusLine` 额度快照钩子（0 额外请求、0 Keychain、0 子进程）。
8. **安全默认模板**：`templates/settings.json` 改回 `defaultMode: "default"`，移除 `skipDangerousModePermissionPrompt`。

---

## 它会做什么 / 不会做什么

| 会做什么 | 不会做什么 |
|---|---|
| 终止 Claude / Desktop Helper / `node`/`bun` 拉起的 CLI 进程 | **不删除项目源码**，不碰任何 `.git/` 目录 |
| 清除 `~/.claude.json*`（含 `.tmp.*` / `*.bak*`）与配置目录（支持 `CLAUDE_CONFIG_DIR`） | **不静默扫描整个 `$HOME`**（只清理显式配置的 `CLEAN_ROOTS`） |
| 动态通配清空 Keychain 中全部 Claude / Anthropic 凭证 | **不删除 MMS / OpenCode / Paseo / Droid / Orca 等工具本体** |
| 清理 Desktop `ant-did` / `Claude-3p` / `Services` / `NativeMessagingHosts` / 缓存 | **不自动登录 Claude**（重装后手动 OAuth） |
| 清理 Chromium 系 `Network/Cookies` / `IndexedDB`（可选）与环境变量污染扫描 | **不保证绕过平台风控**（本工具仅供开发调试与环境隔离） |
| 白名单全量恢复自定义资产与 `mcpServers`（支持零软链实体模式） | **不向任何外部服务器上传本地数据** |

---

## 快速使用流程

> **⚠️ 必须在系统原生 Terminal / iTerm2 中运行**，严禁在 Claude / MMS 会话内运行（脚本检测到 `$HOME` 虚拟化会直接退出）。

### Step 1: 可选配置路径

```bash
mkdir -p ~/.config/claudefxxk
cat > ~/.config/claudefxxk/config.sh << 'EOF'
SCAN_ROOTS=("$HOME/your-project-a")
CLEAN_ROOTS=("$HOME/your-project-a")
MCP_PROJECTS=("$HOME/your-project-a")
EOF
```

### Step 2: 全量无损备份自定义资产

```bash
./scripts/backup-missing-to-safe-zone.sh
```

输出至 `~/claude_safe_zone/backup-run-YYYYMMDD-HHMMSS/`（自动脱敏 `settings*.json` 并单独导出用户级 `mcpServers`）。

### Step 3: Dry-Run 预演 → 正式清理与恢复

```bash
# 先 Dry-Run 确认全部操作（不删任何文件）
DRY_RUN=1 ./scripts/claude-nuke-and-restore.sh

# 如需启用独立零软链隔离目录（强烈推荐，与第三方内置 runner 彻底分家）：
# CLAUDE_CONFIG_DIR="$HOME/.claude-isolated" ./scripts/claude-nuke-and-restore.sh
./scripts/claude-nuke-and-restore.sh
```

### Step 4: 安装 Fail-Closed 代理守卫 & 启动独立浏览器

```bash
# 安装 fail-closed claude-guard（宁断勿换，exit 97 拒启）
./scripts/setup-proxy.sh
source ~/.zshrc

# 启动独立隔离浏览器（OAuth 登录时将终端链接粘贴进此窗口）
./scripts/launch-isolated-browser.sh \
  --port 7891 --expect-ip <YOUR_EXIT_IP> --tz Australia/Sydney --lang en-AU
```

### Step 5: 只读自检与断线演练

```bash
./scripts/verify-claude-env.sh --proxy http://127.0.0.1:7891 --expect-ip <YOUR_EXIT_IP> --expect-loc AU --drill
```

---

## 目录结构

```text
.
├── scripts/
│   ├── backup-missing-to-safe-zone.sh  # v4 动态全量资产备份 + 双脱敏 + mcpServers 提取
│   ├── claude-nuke-and-restore.sh      # v4 18 阶段清理与白名单恢复（支持 CLAUDE_CONFIG_DIR 零软链）
│   ├── setup-proxy.sh                  # v4 Fail-Closed 代理守卫安装器（exit 97，零直连回退）
│   ├── verify-claude-env.sh            # v4 只读环境审计 + 断口/漂移/直连演练
│   └── launch-isolated-browser.sh      # v4 防泄露独立 Profile 浏览器启动器
├── templates/
│   ├── settings.json                   # 安全默认模板（defaultMode: default）
│   ├── passive-usage-snapshot.sh       # 零联网纯被动 statusLine 额度快照钩子
│   └── mcp.json                        # 空 MCP 模板
├── docs/
│   ├── isolation-checklist.md          # 完整域名/协议防漏/隔离要点与验证清单
│   ├── EXECUTE.md                      # 执行手册
│   └── review-notes.md                 # 设计决策
├── AGENTS.md                           # 给 AI Agent 的指引
├── LICENSE                             # MIT
├── README.md                           # 中文文档
└── README.en.md                        # English documentation
```

---

## 系统要求与免责声明

- macOS，bash 3.2+，python3，sqlite3（可选，用于深度清理 Cookie DB）。
- 本项目仅供学习、开发调试与本地环境隔离使用，不保证绕过任何平台风控机制，使用本工具产生的后果由使用者自行承担。License: MIT。
