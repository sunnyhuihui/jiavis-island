"""Optional local adapter for your existing, synchronous Python model clients."""

import json
from pathlib import Path
import subprocess
from uuid import uuid4


class Handoff(RuntimeError):
    """No answer was received. The caller must decide how to continue."""


class Declined(RuntimeError):
    """The user explicitly declined the question."""


def _helper():
    relative = Path("jiavis-island.app/Contents/Helpers/jiavis")
    local = Path.home() / "Applications" / relative
    return local if local.is_file() else Path("/Applications") / relative


class Agent:
    """Track one workflow. No credentials or model requests are managed here."""

    def __init__(self, provider, session_id=None, *, show_messages=False, helper=None):
        if provider not in {"deepseek", "huggingface", "gemini", "custom"}:
            raise ValueError("unknown provider")
        self.provider = provider
        self.session_id = session_id or uuid4().hex
        self.show_messages = show_messages
        self.helper = str(helper or _helper())

    def _call(self, action, *args, body=""):
        try:
            result = subprocess.run(
                [self.helper, action, self.provider, self.session_id, *args],
                input=body.encode("utf-8"), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                timeout=90 if action == "ask" else 3, check=True,
            )
            return result.stdout
        except (OSError, subprocess.SubprocessError):
            # Losing the optional status UI must not break an existing model call.
            return None

    def __enter__(self):
        self._call("emit", "working")
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        state = "completed" if exc_type is None else "failed"
        self._call("emit", "idle" if exc_type is KeyboardInterrupt else state)

    def step(self, kind, text):
        """Send explicitly chosen text via stdin. Never place it in process arguments."""
        if kind not in {"user", "assistant", "tool", "result"}:
            raise ValueError("unknown step type")
        self._call("step", kind, body=text[:3600])

    def ask(self, question, options=(), *, multiple=False):
        """Return the answer or raise Handoff / Declined. No implicit positive answer."""
        choices = [{"label": o} if isinstance(o, str) else o for o in options]
        data = json.dumps({"question": question, "options": choices, "multiSelect": multiple}, ensure_ascii=False)
        try:
            reply = json.loads(self._call("ask", body=data) or b"{}")
        except ValueError as exc:
            raise Handoff("Unreadable local response") from exc
        if isinstance(reply, dict):
            if reply.get("action") == "deny":
                raise Declined(reply.get("reason") or "Declined")
            answer = reply.get("answer")
            if reply.get("action") == "answer" and isinstance(answer, str) and answer.strip():
                return answer
        raise Handoff("No answer from jiavis-island")

    def chat(self, client, *, model, messages, **kwargs):
        """DeepSeek / OpenAI-compatible or Hugging Face InferenceClient. Streams pass through."""
        if self.show_messages and isinstance(messages, (list, tuple)):
            for msg in reversed(messages):
                if isinstance(msg, dict) and msg.get("role") == "user" and isinstance(msg.get("content"), str):
                    self.step("user", msg["content"])
                    break
        create = client.chat_completion if self.provider == "huggingface" else client.chat.completions.create
        response = create(model=model, messages=messages, **kwargs)
        if self.show_messages and not kwargs.get("stream") and getattr(response, "choices", None):
            text = getattr(getattr(response.choices[0], "message", None), "content", None)
            if isinstance(text, str):
                self.step("assistant", text)
        return response

    def generate(self, client, *, model, contents, **kwargs):
        """Google Gen AI Python SDK. Structured input remains with the caller."""
        if self.show_messages and isinstance(contents, str):
            self.step("user", contents)
        response = client.models.generate_content(model=model, contents=contents, **kwargs)
        if self.show_messages:
            try:
                text = getattr(response, "text", None)
            except ValueError:
                text = None
            if isinstance(text, str):
                self.step("assistant", text)
        return response
