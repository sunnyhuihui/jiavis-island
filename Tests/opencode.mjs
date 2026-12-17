import { strict as assert } from "node:assert";
import { reporter } from "../integrations/opencode/adapter.mjs";

const sent = [];
const report = reporter("/project", (...args) => sent.push(args));
const event = (type, id, status) => report({ type, properties: { sessionID: id, status: { type: status }, message: "secret" } });
await event("session.idle", "initial");
await event("session.status", "one", "busy");
await event("session.status", "one", "busy");
await event("permission.asked", "one");
await event("permission.replied", "one");
await event("session.idle", "one");
await event("session.status", "two", "busy");
await event("session.error", "two");
await event("session.idle", "two");
await event("message.updated", "three");
assert.deepEqual(sent.map(([id, state]) => id + ":" + state), [
  "one:working", "one:waiting", "one:working", "one:completed", "two:working", "two:failed"
]);
assert(!JSON.stringify(sent).includes("secret"));
console.log("✓ OpenCode adapter state sequence and data minimization");
