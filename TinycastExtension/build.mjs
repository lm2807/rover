// Builds the layout Tinycast installs: package.json, assets/ and one CommonJS file per command.
import { build } from "esbuild";
import { cpSync, mkdirSync, rmSync } from "node:fs";

rmSync("dist", { recursive: true, force: true });
mkdirSync("dist");
await build({
  entryPoints: { "add-task": "src/add-task.jsx" },
  outdir: "dist",
  bundle: true,
  platform: "node",
  format: "cjs",
  jsx: "automatic",
  external: ["@raycast/api", "react", "react/jsx-runtime"],
});
cpSync("package.json", "dist/package.json");
cpSync("assets", "dist/assets", { recursive: true });
