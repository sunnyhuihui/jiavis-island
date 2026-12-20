"""Exercise the bundled helper with offline SDK stand-ins and an isolated event folder."""
import json
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace as Box
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "integrations"))
from jiavis_agent import Agent, Handoff, Declined

helper = Path(sys.argv[1]).resolve()
messages = [{"role": "system", "content": "private-directive"}, {"role": "user", "content": "private-message"}]
calls = []
answer = Box(choices=[Box(message=Box(content="private-output", reasoning_content="private-internal"))])


def complete(**kwargs):
    calls.append(kwargs)
    return answer


def check():
    client = Box(chat=Box(completions=Box(create=complete)), chat_completion=complete,
                 models=Box(generate_content=lambda **_: Box(text="private-output")))
    for name in ("deepseek", "huggingface", "gemini"):
        with Agent(name, "fixture", helper=helper, show_messages=True) as run:
            if name == "gemini":
                assert run.generate(client, model="test", contents="private-message").text == "private-output"
            else:
                assert run.chat(client, model="test", messages=messages, temperature=0.4) is answer
                assert calls[-1] == {"model": "test", "messages": messages, "temperature": 0.4}
            try:
                run.ask("private-question", ["one", "two"])
            except Handoff:
                pass
            else:
                raise AssertionError("offline should hand off")
    try:
        with Agent("custom", "failure", helper=helper):
            raise RuntimeError("private-error")
    except RuntimeError:
        pass
    data = [p.read_text() for p in (Path(os.environ["JIAVIS_TEST_ROOT"]) / "Events").glob("*.json")]
    assert not any("private-" in record for record in data)
    assert {s["id"]: s["state"] for s in map(json.loads, data)} == {
        "custom:failure": "failed",
        "deepseek:fixture": "completed", "huggingface:fixture": "completed", "gemini:fixture": "completed",
    }
    with patch.object(Agent, "_call") as command:
        run = Agent("deepseek")
        run.chat(client, model="test", messages=messages)
        command.assert_not_called()
        run.show_messages = True
        run.chat(client, model="test", messages=messages)
        assert [c.kwargs["body"] for c in command.call_args_list] == ["private-message", "private-output"]
        command.return_value = b'{"action":"deny", "reason":"no"}'
        try:
            run.ask("test")
        except Declined as exc:
            assert str(exc) == "no"
        else:
            raise AssertionError("deny must be explicit")
        command.return_value = b'{"action":"answer", "answer":"hello"}'
        assert run.ask("test") == "hello"
    print("✓ Offline DeepSeek, Hugging Face, Gemini and custom scripts, privacy, handoff and errors")


with TemporaryDirectory() as root:
    os.environ["JIAVIS_TEST_ROOT"] = root
    check()
