import { Plugin } from "@opencode/plugin";
import { reporter } from "./adapter.mjs";

export default Plugin.define({
  id: "jiavis-island",
  setup(ctx) {
    const stop = new AbortController();
    const report = reporter(ctx.location.directory);
    void (async () => {
      try {
        for await (const event of ctx.event.subscribe({ signal: stop.signal })) await report(event);
      } catch {
        if (!stop.signal.aborted) console.warn("jiavis-island: event stream stopped");
      }
    })();
    return () => stop.abort();
  },
});
