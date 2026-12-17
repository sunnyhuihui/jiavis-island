import { reporter } from "./adapter.mjs";

export const JiavisIsland = async ({ directory }) => {
  const report = reporter(directory);
  return { event: async ({ event }) => report(event) };
};
