# Tonari Codex Hooks

[Tonari](../README.md)

`UserPromptSubmit` 写入「接收」，`PreModelRequest` 在采样请求开始前写入「分析」。TonariMac 可以按会话和回合读取这两条边界，工具和回合结束继续从 Codex 的会话日志读取。

## 从 Mac 应用安装

首次监控或升级后，确认在同一 Codex 目录安装。取消后可从菜单「设置 Codex Hook…」重试。只在安装时请求写入，监控书签仍为只读。安装器将包内 tonari_hook.py.txt 保存为 tonari/tonari_hook.py，在 hooks.json 追加缺失的事件，保留已有项。遇到不同脚本或其他路径的同名命令时停止，请核对已有配置。维护脚本时同步更新包内副本。

在 Codex 设置 → Hooks 信任 UserPromptSubmit 和 PreModelRequest 后新开会话。应用更新不改变已注册命令。停止监控不会移除已安装的 Hook。

## 手动安装

1. 保留 `tonari_hook.py` 在固定的本机路径。将 [hooks.example.json](hooks.example.json) 中两处 `/ABSOLUTE/PATH/codex-hooks/tonari_hook.py` 替换为脚本绝对路径，保留路径引号。示例使用 `/usr/bin/python3`，也可改成已安装的 Python 3 绝对路径。
2. 找到本次 Codex 使用的 `$CODEX_HOME/hooks.json`，默认是 `~/.codex/hooks.json`。文件尚未存在时，可以将填好路径的示例保存到这里。已有文件时保留现有配置，把示例 `hooks` 对象中的两个数组项分别追加到对应事件的数组中。缺少某个事件时才新增同名键。每个事件只加一次 Tonari 命令。若同一层已经在 `config.toml` 的 `[hooks]` 注册 Hook，沿用现有格式，避免同一命令注册两次。
3. 新开本地 Codex 会话。在 CLI 中打开 `/hooks`，或在桌面端通过输入区 **Review hooks** 或 **Settings > Hooks** 审阅并信任这两条定义。若需移除，只删除先前加入的两条 Tonari 定义。 [Codex Hook 配置和信任](https://learn.chatgpt.com/docs/hooks#review-and-trust-hooks)

本机独立 CLI 0.167.0 和桌面端打包的 0.177.1 均已对照版本源码确认 `PreModelRequest` 的事件和输入字段。旧版若只支持 `UserPromptSubmit`，只合并这一项，后续由现有会话日志提供状态。Hook 需要客户端启用并信任。`PreModelRequest` 在每次尝试前触发，同一回合重试或发起下一次请求时可有多条事件。此时间点表示开始尝试，能否发出请求或得到响应由 Codex 的后续流程决定。 [0.167.0 源码](https://github.com/openai/codex/blob/rust-v0.167.0/codex-rs/hooks/src/events/model_request.rs) · [0.177.1 源码](https://github.com/openai/codex/blob/rust-v0.177.1/codex-rs/hooks/src/events/model_request.rs) · [事件触发时机](https://learn.chatgpt.com/docs/hooks#premodelrequest-and-postmodelrequest)

## 事件文件

文件是 `$CODEX_HOME/tonari-hook-events.jsonl`。未设置环境变量时，优先从标准 `sessions/YYYY/MM/DD/rollout-…jsonl` 或 `archived_sessions/rollout-…jsonl` 路径推断目录，再回退到 `~/.codex`。TonariMac 的目录授权需指向同一目录。

每条事件是单独一行 UTF-8 JSON。

```jsonl
{"version":1,"event":"prompt_received","sessionId":"01934256-789a-7bcd-8ef0-123456789abc","turnId":"turn-1","at":1797052800.01,"title":"修复配对后断线"}
{"version":1,"event":"model_requested","sessionId":"01934256-789a-7bcd-8ef0-123456789abc","turnId":"turn-1","at":1797052800.09}
```

| 字段 | 含义 |
| --- | --- |
| `version` | 固定为数字 `1`。 |
| `event` | `prompt_received` 或 `model_requested`。 |
| `sessionId` | Codex 输入中的 `session_id`，规范化为小写 UUID。 |
| `turnId` | Codex 输入中的 `turn_id`。 |
| `at` | Hook 开始处理时本机时钟的 Unix 秒数，可带小数。 |
| `title` | 可选。仅接收事件包含，从能识别的行动语句提取简短标题，上限 96 UTF-8 字节。 |

脚本用 Python 标准库本地处理，创建文件时使用 `0600` 权限，每条记录一次追加。已有文件需要由当前用户独占读取和写入。标题跳过单独的「开始修改」一类过渡语，并保留「修复配对断线」一类简短指令。文本行含路径分隔符或常见凭据特征时跳过。写入字段见上表，`transcript_path` 用于定位目录。脚本保持标准输出和标准错误为空，输入无效、超过 8 MiB 或写入失败时静默退出。

子 Agent 事件会被跳过，以免影响共享会话 ID 的主线程。新版提供 `kind` 时，只把 `sampling` 请求映射为「分析」。同一回合的消费方可用时间戳处理重试和后续输入。 [Codex Hook 公共输入字段](https://learn.chatgpt.com/docs/hooks#common-input-fields)
