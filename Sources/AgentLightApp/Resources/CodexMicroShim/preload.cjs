// Adapted from maxxspotter/codex-micro-app at cf323ada1e9716073d0748caea503f6e0974ba1c.
// See LICENSE in this directory.
const { defaultSocketPath, installHook } = require("./patch.cjs");

try {
  installHook({ socketPath: defaultSocketPath() });
} catch (error) {
  try {
    process.stderr.write(`[nuphymicro-codex-micro-shim] ${error.stack || error.message}\n`);
  } catch {
    // A compatibility failure must not crash ChatGPT.
  }
} finally {
  const previousNodeOptions = process.env.NUPHYMICRO_PREVIOUS_NODE_OPTIONS;
  if (previousNodeOptions) process.env.NODE_OPTIONS = previousNodeOptions;
  else delete process.env.NODE_OPTIONS;
  delete process.env.NUPHYMICRO_PREVIOUS_NODE_OPTIONS;
}
