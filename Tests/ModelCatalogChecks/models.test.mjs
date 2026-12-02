import assert from "node:assert/strict";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { fetchCodexModels, validateModelSelection, validModelID, validReasoning, DEFAULT_MODEL, DEFAULT_REASONING, checkCodexUpdate, installCodexUpdate } from "../../Sources/PaperLibrary/Resources/LibrarySeed/Automation/codex-models.mjs";

const fixture = fileURLToPath(new URL("./mock-app-server.mjs", import.meta.url));
const fetchFixture = (mode, timeoutMs = 2000) => fetchCodexModels(process.execPath, { args: [fixture, mode], timeoutMs });

test("defaults are GPT-6.2 Sol Low, independent of the CLI default", () => {
  assert.equal(DEFAULT_MODEL, "gpt-6.2-sol");
  assert.equal(DEFAULT_REASONING, "low");
  assert.ok(validModelID("future/model-v2"));
  assert.ok(!validModelID("--unsafe"));
  assert.ok(!validModelID("bad model"));
  assert.ok(validReasoning("ultra"));
  assert.ok(!validReasoning("--high"));
});

test("catalog handshake, pagination, chunking, hidden rows, deduplication and model-specific reasoning", async () => {
  const catalog = await fetchFixture("normal");
  assert.deepEqual(catalog.models.map(model => model.id), ["gpt-6-sol", "gpt-6.2-sol", "future/model-v2"]);
  assert.equal(catalog.codexPath, process.execPath);
  assert.ok(!Number.isNaN(Date.parse(catalog.fetchedAt)));
  assert.equal(catalog.models[2].defaultReasoningEffort, "none");
  validateModelSelection(catalog, DEFAULT_MODEL, DEFAULT_REASONING);
  validateModelSelection(catalog, "future/model-v2", "ultra");
  assert.throws(() => validateModelSelection(catalog, "missing-model", "xhigh"), /not available/);
  assert.throws(() => validateModelSelection(catalog, "gpt-6.2-sol", "ultra"), /does not support/);
});

for (const [mode, pattern] of [
  ["malformed", /invalid/], ["exit", /exited/], ["empty", /No selectable/],
  ["cycle", /pagination/], ["rpc-error", /could not list/], ["oversized", /oversized/],
]) {
  test(`catalog lookup rejects ${mode}`, async () => {
    await assert.rejects(fetchFixture(mode), pattern);
  });
}

test("catalog lookup has a bounded timeout", async () => {
  await assert.rejects(fetchFixture("timeout", 100), /timed out/);
});

test("catalog lookup reports a missing CLI", async () => {
  await assert.rejects(fetchCodexModels("/nonexistent/paper-library-test-codex"), /could not be started/);
});

test("CLI update uses the official stable channel and verifies the same executable afterward", async () => {
  const cwd = await mkdtemp(join(tmpdir(), "paper-library-cli-update-"));
  const binary = join(cwd, "mock-codex.mjs");
  try {
    await writeFile(binary, [
      "#!" + process.execPath,
      'import { existsSync, writeFileSync } from "node:fs";',
      'const args = process.argv.slice(2).join(" ");',
      'if (args === "--version") console.log("codex-cli " + (existsSync("updated") ? "1.2.0" : "1.1.3"));',
      'else if (args === "update" && !process.env.FIXTURE_NO_CHANGE) writeFileSync("updated", "");',
      'else if (args !== "update" && args !== "update --help") process.exit(2);',
    ].join("\n"), { mode: 0o700 });
    const release = tag => async endpoint => {
      assert.equal(endpoint, "https://releases.openai.com/codex/channels/latest");
      return { ok: true, json: async () => ({ tag_name: tag }) };
    };
    const stable = release("rust-v1.2.0");
    assert.equal(await checkCodexUpdate(binary, { cwd }, release("rust-v1.2.0-beta.1")), null);
    assert.deepEqual(await checkCodexUpdate(binary, { cwd }, stable), { current: "1.1.3", latest: "1.2.0" });
    await assert.rejects(
      installCodexUpdate(binary, { cwd, env: { ...process.env, FIXTURE_NO_CHANGE: "1" } }, stable),
      /Could not update/,
    );
    assert.deepEqual(await installCodexUpdate(binary, { cwd }, stable), { version: "1.2.0" });
    assert.equal(await checkCodexUpdate(binary, { cwd }, stable), null);
  } finally {
    await rm(cwd, { recursive: true, force: true });
  }
});

test("Claude CLI update follows the native channel and uses Homebrew for a cask install", async () => {
  const root = await mkdtemp(join(tmpdir(), "paper-library-claude-update-"));
  const { mkdir, readFile, symlink } = await import("node:fs/promises");
  const { checkClaudeUpdate, installClaudeUpdate } = await import("../../Sources/PaperLibrary/Resources/LibrarySeed/Automation/claude-cli.mjs");
  try {
    const marker = join(root, "updated");
    const config = join(root, "config");
    await mkdir(config);
    await writeFile(join(config, "settings.json"), '{"autoUpdatesChannel":"stable"}');
    const env = { ...process.env, CLAUDE_CONFIG_DIR: config, FIXTURE_MARKER: marker };
    const versionCLI = [
      "#!" + process.execPath,
      'import { existsSync, writeFileSync } from "node:fs";',
      'if (process.argv[2] === "--version") console.log((existsSync(process.env.FIXTURE_MARKER) ? "2.2.0" : "2.1.0") + " (Claude Code)");',
      'else if (process.argv[2] === "update") writeFileSync(process.env.FIXTURE_MARKER, "native");',
      'else process.exit(7);',
    ].join("\n");
    const binary = join(root, "claude");
    await writeFile(binary, versionCLI, { mode: 0o700 });
    const release = async endpoint => {
      assert.equal(endpoint, "https://downloads.claude.ai/claude-code-releases/stable");
      return { ok: true, text: async () => "2.2.0\n" };
    };
    assert.deepEqual(await checkClaudeUpdate(binary, { env }, release), { current: "2.1.0", latest: "2.2.0" });
    assert.deepEqual(await installClaudeUpdate(binary, { env }, release), { version: "2.2.0" });
    assert.equal(await readFile(marker, "utf8"), "native");
    await rm(marker);

    const cask = join(root, "Caskroom", "claude-code@latest", "2.1.0");
    const bin = join(root, "bin");
    await mkdir(cask, { recursive: true });
    await mkdir(bin);
    await writeFile(join(cask, "claude"), versionCLI, { mode: 0o700 });
    const symlinked = join(bin, "claude");
    await symlink(join(cask, "claude"), symlinked);
    await writeFile(join(bin, "brew"), "#!" + process.execPath + '\nimport { writeFileSync } from "node:fs";\nwriteFileSync(process.env.FIXTURE_MARKER, process.argv.slice(2).join(" "));\n', { mode: 0o700 });
    const caskRelease = async endpoint => {
      assert.equal(endpoint, "https://formulae.brew.sh/api/cask/claude-code@latest.json");
      return { ok: true, json: async () => ({ version: "2.2.0" }) };
    };
    assert.deepEqual(await installClaudeUpdate(symlinked, { env }, caskRelease), { version: "2.2.0" });
    assert.equal(await readFile(marker, "utf8"), "upgrade --cask claude-code@latest");
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});
