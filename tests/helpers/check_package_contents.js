#!/usr/bin/env node

const fs = require("fs");

const packJsonPath = process.argv[2];
if (!packJsonPath) {
  console.error("Usage: check_package_contents.js <npm-pack-json>");
  process.exit(2);
}

const packs = JSON.parse(fs.readFileSync(packJsonPath, "utf8"));
const pack = Array.isArray(packs) ? packs[0] : packs.g8ldfish;
const paths = new Set(pack.files.map((file) => file.path));
const required = [
  "package.json",
  "g8ldfish.sh",
  "resume.sh",
  "bin/g8ldfish.js",
  "bin/g8ldfish",
  "bin/goldfish",
  "bin/gf",
  "bin/g8",
  "funcs/help/g8ldfish.txt",
  "funcs/help/run.txt",
  "funcs/helpers.sh",
  "prompts/shared/PROGRESS_MARKERS.md",
  "adapters/coding_agents/codex/adapter.sh",
  "adapters/ticket_managers/atoshell/operations.sh",
  ".g8ldfish.example/config.env",
];

const missing = required.filter((path) => !paths.has(path));
if (missing.length) {
  console.error(`Missing package files: ${missing.join(", ")}`);
  process.exit(1);
}

const forbidden = [...paths].filter(
  (path) => path.startsWith("tests/") || path.startsWith(".github/"),
);
if (forbidden.length) {
  console.error(`Unexpected package files: ${forbidden.join(", ")}`);
  process.exit(1);
}
