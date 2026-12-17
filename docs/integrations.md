# Agent 接入和故障排查

## 默认接入

「设置 → 接入 Agent → 本地会话」可以分别开启、停用和指定三个客户端的日志目录。目录变化后立即重建监听，首次加载不会重放历史通知。可直接选择下表中的目录，或选择包含该目录的客户端主目录。更改日志目录不会迁移可选 Hook。远程主机、未挂载的容器目录和其他用户的会话需要单独上报。

| 来源 | 默认目录 | 关联数据 |
| --- | --- | --- |
| Codex | `~/.codex/sessions` | `rollout-*.jsonl` 与相邻的 `session_index.jsonl` |
| Claude Code | `~/.claude/projects` | 主会话与子任务 JSONL |
| WorkBuddy | `~/.workbuddy/projects` | JSONL 和相邻的 `workbuddy.db` |

WorkBuddy 适配的是 5.x 本机数据格式。数据库以只读方式打开，仅查询 `sessions` 中最近的状态、时间、ID、项目路径和可选标题。已删除的会话在已知时会被过滤。数据库缺失或格式不兼容时仍尝试使用日志，某些版本可能缺少结束事件。WorkBuddy 与 CodeBuddy 的接入方式不同。

首次发现和定期补扫取最近 24 小时内更新的最多 100 个日志。大文件读取至多 128 KiB 的开头和 512 KiB 的尾部。活跃 Codex 会话缺少起点时，会按回合 ID 对日志分段取样。只有确认找到同一轮的更早事件才会跳过中间内容。随后每个文件向前查找至多 16 MiB 的开始标记，单轮额外读取总预算为 32 MiB。起点以日志事件为准。常规更新按偏移增量读取，半行留待下一次写入。超过 256 KiB 的行会跳过。短时间内大批量写入可能漏掉中间事件。FSEvents 合并变化，定期补扫处理丢失事件。客户端格式变化可能导致状态滞后。

## 时间和额度

刘海展开到会话页后，活跃行的时钟每秒刷新。处理时长从本轮开始算，工具调用不会重置。待确认显示等待时长，结束时优先采用客户端给出的用时或起止时间。起点未知时，进行中显示已观测时长的下界，其他行可回退到最近活动时间。客户端报告一轮结束不等于任务实际成功。

会话标题从 Codex 的本地 `session_index.jsonl` 获取，未命名时使用项目名。点击 Codex 会话尝试打开系统注册的 `codex://threads/<uuid>` 深链。是否可用取决于安装的客户端。无法发起跳转时回到项目目录。其他来源默认打开项目目录。右键会话可复制 ID。

Claude Code 的 `subagents/agent-*.jsonl` 按主会话 ID 和子任务 ID 分开记录。可选 Hook 依据 `agent_id` 关联同一子任务。子任务停止不会将主会话标成已完成。子任务行上的“复制会话 ID”复制所属的主会话 ID。

“剩余额度”按 100% 减去已用比例计算，取最新带时间的 Codex `token_count.rate_limits` 快照。时间窗口按实际分钟数换算，重置时刻按本地时间显示。没有快照或已过期就隐藏，不根据 token 用量猜测套餐余额。最新快照可能来自另一个登录账号，不适合据此核算费用。参见 [Codex 限额窗口定义](https://developers.openai.com/codex/app-server/#rate-limits-chatgpt)。

悬停或右键点击一条 Codex 会话，查看该会话的上下文剩余 token。计算使用 `info.model_context_window - info.last_token_usage.total_tokens`，最少显示 0。不会使用累计消耗 `total_token_usage`。数据缺失、无效或刚收到上下文压缩事件时，等待新的有效快照。上下文余量可能随压缩增加，和套餐额度无换算关系。参见 [Codex 对上下文占用的定义](https://github.com/openai/codex/blob/main/codex-rs/tui/src/token_usage.rs)。

## 可选 Hook

在“设置 → 接入 Agent → 客户端 Hook”逐个确认。只处理标准 JSON，拒绝覆写符号链接、无效 JSON 或不支持的结构。已有文件在同目录以 `.jiavis-<UUID>.bak` 备份。写入会重排 JSON 格式，删除接入时仅移除本工具的命令。更换应用路径时先移除再接入。

| 客户端 | 配置位置 | 事件 |
| --- | --- | --- |
| [Codex](https://developers.openai.com/codex/hooks/) | ~/.codex/hooks.json | PermissionRequest 只提醒，仍由客户端审批。使用 /hooks 审阅并信任 |
| [Claude Code](https://code.claude.com/docs/en/hooks) | ~/.claude/settings.json | UserPromptSubmit、PreToolUse、PostToolUse、PermissionRequest、Stop、StopFailure、Notification、SubagentStart、SubagentStop |
| [Gemini CLI](https://geminicli.com/docs/hooks/reference/) | ~/.gemini/settings.json | BeforeAgent、BeforeTool、AfterTool、AfterAgent、Notification（ToolPermission 仅提醒） |
| [Cursor](https://cursor.com/docs/agent/hooks) | ~/.cursor/hooks.json | beforeSubmitPrompt、postToolUse、stop |
| [CodeBuddy](https://www.codebuddy.cn/docs/ide/Features/Hooks) | ~/.codebuddy/settings.json | UserPromptSubmit、PreToolUse、PostToolUse、Stop |
| [GitHub Copilot CLI](https://docs.github.com/en/copilot/reference/hooks-reference) | ~/.copilot/hooks/jiavis-island.json | userPromptSubmitted、postToolUse、agentStop |

接入后重启客户端并完成相应的信任流程。客户端版本、项目设置或组织策略可能使用户级 Hook 不生效。接入状态表示配置文件已写入，实际以一次本地回合的新事件为准。设置中“移除”可取消接入。紧急恢复时先关闭客户端，对照备份检查后再恢复变更，避免覆盖之后的其他配置。

## OpenCode

在「设置 → 接入 Agent → 插件与脚本」选择 [V2](https://opencode.ai/docs/plugins/) 或 [V1](https://opencode.ai/docs/build/plugins/migrate-v1/)，点击「安装插件」并重启 OpenCode。应用从 `integrations/opencode` 中的适配器生成自包含插件 `~/.config/opencode/plugins/jiavis-island.js`。若已手动接入，先检查现有文件以免重复上报。插件只传递会话 ID、状态和工作目录。

移除时会校验插件内容摘要，保留手动编辑过的文件。改变应用安装位置前请先移除原插件。仓库测试覆盖状态映射与安装流程，实际事件还受客户端版本影响。

## 命令行

应用位于个人应用目录时可执行以下命令。系统安装时把路径前缀替换成 /Applications。

```sh
JIAVIS="$HOME/Applications/jiavis-island.app/Contents/Helpers/jiavis"
"$JIAVIS" doctor
"$JIAVIS" status
"$JIAVIS" status --json
```

`doctor` 只输出计数和读取量。`status` 含项目名，JSON 还包含会话 ID 和绝对路径，公开前请脱敏。

脚本可以在实际工作目录中报告自己的状态。给每个并发工作分配不同的 ID，并在结束时显式报告完成、失败或停止。

```sh
id="build-$(uuidgen)"
"$JIAVIS" emit custom "$id" working
if make test; then
    "$JIAVIS" emit custom "$id" completed
else
    "$JIAVIS" emit custom "$id" failed
    exit 1
fi
```

支持 `working`、`waiting`、`completed`、`failed`、`idle`。自定义工作流可以指定 `custom`，也可以复用 `jiavis --help` 中的来源名。来源名本身不代表自动接入。

## 没有看到新会话时

1. 用菜单栏的“Agent 会话”排除显示器位置问题。取消“只看进行中和待确认”筛选，点击刷新。
2. 运行 doctor，确认日志目录可读且客户端确实在本机更新日志。查看时间窗口和最近事件。
3. 对于可选 Hook，检查接入位置、信任状态、客户端版本和应用路径。先用 emit 测试界面，再检查客户端。
4. 对于按键冲突，改用设置中可注册的组合键。单按修饰键可能需要输入监控，未授权时可尝试 ⌥J 或菜单栏入口。重新签名或移动应用后，系统可能要求重新授权。
