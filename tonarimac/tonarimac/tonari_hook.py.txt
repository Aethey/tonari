"""Write local Tonari events from Codex command hook input."""

import fcntl
import json
import os
from pathlib import Path
import re
import stat
import sys
import time
import uuid


EVENTS = {
    "UserPromptSubmit": "prompt_received",
    "PreModelRequest": "model_requested",
}
EVENT_FILE = "tonari-hook-events.jsonl"
MAX_INPUT_BYTES = 8 * 1024 * 1024
MAX_TITLE_BYTES = 96

ROLLOUT_PATH = re.compile(
    r"(/.*)/(?:sessions/[0-9]{4}/[0-9]{2}/[0-9]{2}|archived_sessions)/rollout-[^/]+\.jsonl"
)
CLAUSE_END = re.compile(r"[。！？；!?;，,]+|\.(?=\s|$)|另外|此外|不过|但是")
ACTION = re.compile(
    r"修复|修正|修改|改成|改为|实现|新增|添加|加一个|加个|加上|加入|优化|调整|更新|重构|检查|排查|处理"
    r"|显示|隐藏|移除|删除|支持|同步|接入|恢复|整理|补充|切换|启用|关闭|実装|追加|変更|改善|調整|対応|確認|表示|削除|同期|復元|作成"
    r"|\b(?:fix|add|implement|update|change|remove|review|check|investigate|improve|show|hide|restore|rename|support|create|sync|enable|disable|refactor)\b",
    re.I,
)
LEADING_OBJECT = re.compile(r"^(?:请)?[把将让给]|[ぁ-ゖァ-ヺ]")
SENSITIVE_TEXT = re.compile(
    r"[/\\<>{}]|[\ud800-\udfff]"
    r"|密钥|令牌|口令|密码|凭据|パスワード|秘密鍵"
    r"|\b[\w.+-]+@[\w.-]+\.[a-z]{2,}"
    r"|\b(?:api[ _-]*keys?|private[ _-]*keys?|passwords?|passwd|passphrases?|"
    r"tokens?|secrets?|bearer|credentials?|authorization|pwd)\b"
    r"|\b(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-)"
    r"|\b[a-z\d_+=-]{24,}\b",
    re.I,
)


def title_excerpt(prompt):
    if not isinstance(prompt, str):
        return None

    for line in prompt[:2048].splitlines()[:12]:
        line = line.strip()
        if line.startswith(("```", "~~~")):
            break
        if line.startswith("#") or SENSITIVE_TEXT.search(line):
            continue
        for clause in CLAUSE_END.split(line):
            clause = clause.strip()
            action = ACTION.search(clause)
            if not action:
                continue
            if not LEADING_OBJECT.search(clause):
                if action.end() == len(clause):
                    continue
                clause = clause[action.start():]
            title = " ".join(clause.strip(" *-#。.!?：:").split())
            if len(title) <= 2 or title in {"修改一下", "修复一下", "处理一下", "检查一下"}:
                continue
            encoded = title.encode("utf-8")
            if len(encoded) > MAX_TITLE_BYTES:
                marker = "…".encode("utf-8")
                return encoded[:MAX_TITLE_BYTES - len(marker)].decode("utf-8", errors="ignore").rstrip() + "…"
            return title
    return None


def codex_home(transcript_path):
    configured_home = os.environ.get("CODEX_HOME")
    if configured_home:
        return Path(configured_home).expanduser()

    if isinstance(transcript_path, str):
        match = ROLLOUT_PATH.fullmatch(transcript_path)
        if match:
            return Path(match.group(1))
    return Path.home() / ".codex"


def append_event(directory, event):
    line = (json.dumps(event, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")
    flags = os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK
    descriptor = os.open(directory / EVENT_FILE, flags, 0o600)
    try:
        info = os.fstat(descriptor)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or info.st_nlink != 1:
            return
        if info.st_mode & 0o077:
            return

        # Keep the offset and rollback exclusive if the filesystem accepts a short write.
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        start = os.lseek(descriptor, 0, os.SEEK_END)
        if os.write(descriptor, line) != len(line):
            os.ftruncate(descriptor, start)
    finally:
        os.close(descriptor)


def main():
    observed_at = time.time()
    raw = sys.stdin.buffer.read(MAX_INPUT_BYTES + 1)
    if len(raw) > MAX_INPUT_BYTES:
        return

    payload = json.loads(raw)
    if not isinstance(payload, dict) or payload.get("agent_id") or payload.get("agent_type"):
        return

    hook_name = payload.get("hook_event_name")
    event_name = EVENTS.get(hook_name) if isinstance(hook_name, str) else None
    session_id = payload.get("session_id")
    turn_id = payload.get("turn_id")
    if not event_name or not isinstance(session_id, str) or not isinstance(turn_id, str):
        return
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", turn_id):
        return
    if event_name == "model_requested" and payload.get("kind", "sampling") != "sampling":
        return

    event = {
        "version": 1,
        "event": event_name,
        "sessionId": str(uuid.UUID(session_id)),
        "turnId": turn_id,
        "at": observed_at,
    }
    if event_name == "prompt_received":
        title = title_excerpt(payload.get("prompt"))
        if title:
            event["title"] = title

    append_event(codex_home(payload.get("transcript_path")), event)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError):
        # A missing display update must not affect the Codex turn or expose input.
        pass
