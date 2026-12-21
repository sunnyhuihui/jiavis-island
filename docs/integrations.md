# Agent 接入和故障排查

## 默认接入

「设置 → 接入 Agent → 本地会话」可以分别开启、停用和指定四个客户端的日志目录。目录变化后立即重建监听，首次加载不会重放历史通知。可直接选择下表中的目录，或选择包含该目录的客户端主目录。更改日志目录不会迁移可选 Hook。远程主机、未挂载的容器目录和其他用户的会话需要单独上报。

| 来源 | 默认目录 | 关联数据 |
| --- | --- | --- |
| Codex | `~/.codex/sessions` | `rollout-*.jsonl` 与相邻的 `session_index.jsonl` |
| Claude Code | `~/.claude/projects` | 主会话与子任务 JSONL |
| WorkBuddy | `~/.workbuddy/projects` | JSONL 和相邻的 `workbuddy.db` |
| Gemini CLI | `~/.gemini/tmp` | 项目 `chats` 下的 `session-*.jsonl` 和不超过 4 MiB 的旧版 `session-*.json` |

WorkBuddy 适配的是 5.x 本机数据格式。数据库以只读方式打开，仅查询 `sessions` 中最近的状态、时间、ID、项目路径和可选标题。已删除的会话在已知时会被过滤。数据库缺失或格式不兼容时仍尝试使用日志，某些版本可能缺少结束事件。WorkBuddy 与 CodeBuddy 的接入方式不同。

首次发现和定期补扫取最近 24 小时内更新的最多 100 个日志。大文件读取至多 128 KiB 的开头和 512 KiB 的尾部。活跃 Codex 会话缺少起点时，会按回合 ID 对日志分段取样。只有确认找到同一轮的更早事件才会跳过中间内容。随后每个文件向前查找至多 16 MiB 的开始标记，单轮额外读取总预算为 32 MiB。起点以日志事件为准。常规更新按偏移增量读取，半行留待下一次写入。超过 256 KiB 的行会跳过。短时间内大批量写入可能漏掉中间事件。FSEvents 合并变化，定期补扫处理丢失事件。客户端格式变化可能导致状态滞后。

## 阅读对话

列表默认折叠。点会话只读取对应日志的近期片段，默认隐藏工具调用与结果状态，先看最近 40 条可见记录，可扩至 160 条。详情中的 JSONL 首次最多读末尾 8 MiB，扩展后上限 24 MiB，正常追加只读取新增数据，超过 4 MiB 的单行会跳过。旧版 Gemini 使用有大小限制的整份 JSON。跟随最新时自动滚动，点底部按钮可暂停滚动。收起、返回列表或切换标签后停止读取该会话详情。

支持 Markdown、常用 HTML 标签、表格和代码块。文件链接按项目路径解析，点卡片用 Quick Look 查看，右键可暂存或复制地址。图片来自本机文件或消息内嵌数据，远程图片仅按链接显示。普通消息最长 24,000 字符，工具摘要最多 700 字符，内部推理和工具原始输出不展示。只有状态事件的会话可能没有对话可显示。不同客户端或版本的格式变化可能导致缺项。

## 补充指引与停止

在进行中的 Codex 或 WorkBuddy 会话里输入指引，点发送或按 **⌘↩**。指引上限 8 KiB，超过时可继续编辑。停止请求只针对正在处理的任务。两种控制途径均在用户操作时才连接。

1. **Codex 本机服务**读取当前用户已有的 `~/.codex/app-server-control/app-server-control.sock`。先查询已加载的线程，再向指定轮次发送 `turn/steer` 或 `turn/interrupt`。线程未加载或轮次变化时不会恢复或新建任务。参见 [Codex App Server](https://developers.openai.com/codex/app-server/)。
2. **桌面控制**适用于支持的 Codex 和 WorkBuddy 界面。先在客户端显示目标会话，保持输入框为空。在「如何接通」中打开系统辅助功能设置，按需授权后重新检测。工作台核对线程链接或唯一匹配的标题，查找当前编辑区及相应按钮。界面版本、语言和控件标签会影响识别。已有草稿会保留。如只写入了文本，请在客户端核对后发送。

未接通时，「复制并前往」会把指引放入系统剪贴板，「前往停止」只负责跳转。WorkBuddy 会打开应用，仍需核对当前会话。没有收到明确回执时，请先确认客户端状态，再决定是否重试。收到客户端或本机辅助程序的回执不代表任务已完成。

## 时间和额度

刘海展开到会话页后，活跃行的时钟每秒刷新。处理时长从本轮开始算，工具调用不会重置。待确认显示等待时长，结束时优先采用客户端给出的用时或起止时间。起点未知时，进行中显示已观测时长的下界，其他行可回退到最近活动时间。客户端报告一轮结束不等于任务实际成功。

会话标题从 Codex 的本地 `session_index.jsonl` 获取，未命名时使用项目名。点击行展开详情，使用详情右上角的箭头尝试打开系统注册的 `codex://threads/<uuid>` 深链。是否可用取决于安装的客户端。无法发起跳转时回到项目目录。WorkBuddy 尝试唤起桌面应用，其他来源默认打开项目目录。右键会话可复制 ID。

Claude Code 的 `subagents/agent-*.jsonl` 按主会话 ID 和子任务 ID 分开记录。可选 Hook 依据 `agent_id` 关联同一子任务。子任务停止不会将主会话标成已完成。子任务行上的“复制会话 ID”复制所属的主会话 ID。

“剩余额度”按 100% 减去已用比例计算，取最新带时间的 Codex `token_count.rate_limits` 快照。时间窗口按实际分钟数换算，重置时刻按本地时间显示。没有快照或已过期就隐藏，不根据 token 用量猜测套餐余额。最新快照可能来自另一个登录账号，不适合据此核算费用。参见 [Codex 限额窗口定义](https://developers.openai.com/codex/app-server/#rate-limits-chatgpt)。

悬停或右键点击一条 Codex 会话，查看该会话的上下文剩余 token。计算使用 `info.model_context_window - info.last_token_usage.total_tokens`，最少显示 0。不会使用累计消耗 `total_token_usage`。数据缺失、无效或刚收到上下文压缩事件时，等待新的有效快照。上下文余量可能随压缩增加，和套餐额度无换算关系。参见 [Codex 对上下文占用的定义](https://github.com/openai/codex/blob/main/codex-rs/tui/src/token_usage.rs)。

## 可选 Hook

在“设置 → 接入 Agent → 客户端 Hook”逐个确认。只处理标准 JSON，拒绝覆写符号链接、无效 JSON 或不支持的结构。已有文件在同目录以 `.jiavis-<UUID>.bak` 备份。写入会重排 JSON 格式，删除接入时仅移除本工具的命令。更换应用路径时先移除再接入。

| 客户端 | 配置位置 | 事件 |
| --- | --- | --- |
| [Codex](https://developers.openai.com/codex/hooks/) | ~/.codex/hooks.json | PermissionRequest 支持单次允许或拒绝。使用 /hooks 审阅并信任 |
| [Claude Code](https://code.claude.com/docs/en/hooks) | ~/.claude/settings.json | UserPromptSubmit、PreToolUse、PostToolUse、PermissionRequest、Stop、StopFailure、Notification、SubagentStart、SubagentStop |
| [Gemini CLI](https://geminicli.com/docs/hooks/reference/) | ~/.gemini/settings.json | BeforeAgent、BeforeTool、AfterTool、AfterAgent、Notification（ToolPermission 仅提醒） |
| [Cursor](https://cursor.com/docs/agent/hooks) | ~/.cursor/hooks.json | beforeSubmitPrompt、postToolUse、stop |
| [CodeBuddy](https://www.codebuddy.cn/docs/ide/Features/Hooks) | ~/.codebuddy/settings.json | UserPromptSubmit、PreToolUse、PostToolUse、Stop |
| [GitHub Copilot CLI](https://docs.github.com/en/copilot/reference/hooks-reference) | ~/.copilot/hooks/jiavis-island.json | userPromptSubmitted、postToolUse、agentStop |

接入后重启客户端并完成相应的信任流程。客户端版本、项目设置或组织策略可能使用户级 Hook 不生效。接入状态表示配置文件已写入，实际以一次本地回合的新事件为准。设置中“移除”可取消接入。紧急恢复时先关闭客户端，对照备份检查后再恢复变更，避免覆盖之后的其他配置。

### 确认与回答

新接入 Codex 或 Claude Code 时会提示同时开启「在刘海确认与回复」。已装过 Hook 的用户可以用同名开关单独控制，默认关闭。工作台与同一应用包内的 `jiavis` 通过本机 Unix 套接字收发单次请求。这个 Hook 通道不开 TCP 端口，消息和回答不会写进事件缓存。另行启用 [Apple Watch](watch.md) 时，同网通道会临时监听选定地址，iCloud 版会同步精简的任务卡和回执，详见[数据范围](privacy.md#apple-watch)。

| 请求 | 在刘海里能做什么 |
| --- | --- |
| Codex / Claude Code 的 `PermissionRequest` | 查看参数，拒绝并选填原因，允许一次，或交回客户端 |
| Claude Code 的 `PreToolUse → AskUserQuestion` | 单选、多选、回答整组问题或自定义回复，提交后保留原问题并回传 `answers` |
| 已选定的 Claude Code 普通文档 `Read` | 可二次确认「以后允许」，在「设置 → 自动确认」中管理或删除 |
| Gemini CLI 的 `ToolPermission` 以及只有日志或状态的会话 | 提醒并引导回原客户端，无代答按钮 |

审批前请核对项目、实际工具与参数。受支持的 `Edit` 可比较原文和替换文本，`Bash` 会突出命令，均可展开原始参数。遇到不支持的字段组合时直接展示完整参数。交互输入超过 16 KiB、参数缺失、请求已过期、客户端不支持回传或应用不在线时，使用客户端自身流程。每条请求单独处理，最长等待 85 秒。脚本、客户端和组织策略可能设置更短的超时。工作台显示已发送，仅说明已回给本机辅助程序。

**本次会话托管**需要启用交互和目标客户端的审批 Hook。右键待处理的 Codex 或 Claude Code 会话，选「开启本次会话托管…」，核对标题、项目和会话编号后确认。托管逐条发送单次许可，包含命令及文件改写、删除。提问和识别到的密码、登录、验证请求仍显示给你。关闭交互、开启隐私模式、移除对应 Hook、会话消失或工作台退出都会结束托管，已批准的操作无法撤回。工作台无法代替客户端或操作系统完成签名和认证。

**持久文档规则**默认关闭，独立于交互开关。只允许在指定项目读取单个未更改的普通文档。关闭交互或退出界面后，先前启用的文档规则仍由辅助程序验证。详细限制见[隐私说明](privacy.md)。

## DeepSeek、Hugging Face 与 Gemini

「设置 → 接入 Agent → 模型接入」可导出 [jiavis_agent.py](../integrations/jiavis_agent.py)。将它放在项目脚本旁，使用 Python 3 和你已经创建的客户端。适配器本身只需标准库，不配置密钥，不登录网站，不扫描模型账户，也不会额外发出模型请求。调用 SDK 仍会按你的客户端配置访问模型服务并可能计费。

```python
from jiavis_agent import Agent

# DeepSeek 的 OpenAI 兼容 client。已有 Hugging Face InferenceClient 时改用 "huggingface"。
with Agent("deepseek") as task:
    response = task.chat(client, model=model, messages=messages)

# 已创建的 Google Gen AI SDK 客户端
with Agent("gemini") as task:
    response = task.generate(google_client, model=google_model, contents=prompt)
```

对应 SDK 见 [DeepSeek](https://api-docs.deepseek.com/)、[Hugging Face InferenceClient](https://huggingface.co/docs/huggingface_hub/en/package_reference/inference_client) 和 [Google Gen AI](https://github.com/googleapis/python-genai)。这里只封装同步调用。流式输出请在 `with` 内迭代或在已有代码中单独上报步骤。异步客户端可将 `with Agent(...)` 放在原有调用的外层，只跟踪生命周期。

默认只上报开始、结束和异常。`show_messages=True` 能显示最后一条纯文本问题与普通文本回答。也可仅用 `step` 发送你挑选的内容。独立问题使用 `ask` 并开启「在刘海确认与回复」，拒绝和未作答分别触发 `Declined`、`Handoff`，交由调用者处理。

```python
from jiavis_agent import Agent, Declined, Handoff

with Agent("huggingface") as task:
    task.step("tool", "检查图片尺寸")
    try:
        size = task.ask("选择输出尺寸", ["512", "1024"])
    except (Declined, Handoff):
        size = None
```

省略会话 ID 时自动生成。自定义应用安装位置可传入 `helper="/path/to/jiavis-island.app/Contents/Helpers/jiavis"`。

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

### 跟踪命令和临时互动

```sh
id="local-$(uuidgen)"
"$JIAVIS" run custom "$id" -- /usr/bin/true
id="question-$(uuidgen)"
printf '%s' '检查输出尺寸' | "$JIAVIS" step deepseek "$id" tool
printf '%s' '{"question":"选择尺寸","options":[{"label":"512"},{"label":"1024"}]}' \
  | "$JIAVIS" ask deepseek "$id"
"$JIAVIS" emit deepseek "$id" completed
```

`run` 保留命令退出码，辅助程序不把参数写入状态文件。`step` 可传入 `user`、`assistant`、`tool`、`result`。`ask` 返回 JSON，其中 `action` 是 `answer`、`deny` 或 `handoff`。只有 `answer` 包含有效回答。交回脚本并不表示用户同意。请勿将回答直接拼接进命令。

## 没有看到新会话时

1. 用菜单栏的“Agent 会话”排除显示器位置问题。取消“只看进行中和待确认”筛选，点击刷新。
2. 运行 doctor，确认日志目录可读且客户端确实在本机更新日志。查看时间窗口和最近事件。
3. 对于可选 Hook，检查接入位置、信任状态、客户端版本和应用路径。先用 emit 测试界面，再检查客户端。
4. 对于按键冲突，改用设置中可注册的组合键。单按修饰键可能需要输入监控，未授权时可尝试 ⌥J 或菜单栏入口。重新签名或移动应用后，系统可能要求重新授权。
