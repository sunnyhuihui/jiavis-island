import { execFile } from "node:child_process";
import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const relative = "Jarvis Island.app/Contents/Helpers/jiavis";
const executable = [join(homedir(), "Applications", relative), join("/Applications", relative)].find(existsSync);

// Never forward message bodies or tool arguments. Errors can be followed by an idle event.
export function reporter(directory, send = emit) {
  const states = new Map();
  return async (event) => {
    const data = event?.properties ?? {};
    const id = data.sessionID ?? data.sessionId ?? event?.sessionID;
    if (typeof id !== "string" || id.length === 0) return;
    const kind = event.type === "session.status" ? "session." + data.status?.type : event.type;
    const next = {
      "session.busy": "working", "session.retry": "working", "session.idle": "completed",
      "session.error": "failed", "permission.asked": "waiting", "question.asked": "waiting",
      "permission.replied": "working", "question.replied": "working",
    }[kind];
    if (!next || states.get(id) === next) return;
    if (next === "completed" && states.get(id) !== "working" && states.get(id) !== "waiting") return;
    states.set(id, next);
    if (states.size > 256) states.delete(states.keys().next().value);
    await send(id, next, directory);
  };
}

function emit(id, state, cwd) {
  if (!executable) return;
  return new Promise((resolve) => {
    execFile(executable, ["emit", "opencode", id, state], { cwd, timeout: 2000 }, () => resolve());
  });
}
