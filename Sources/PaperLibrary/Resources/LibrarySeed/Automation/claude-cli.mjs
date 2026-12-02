import { execFile, spawn } from "node:child_process";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { createInterface } from "node:readline";
import { promisify } from "node:util";
import { compareVersions, validReasoning } from "./codex-models.mjs";

const exec = promisify(execFile);
const isolatedOptions = [
  "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}', "--setting-sources", "",
  "--disable-slash-commands", "--no-session-persistence",
];
const streamOptions = ["--input-format", "stream-json", "--output-format", "stream-json", "--verbose"];
export const validClaudeModel = (value) => typeof value === "string" && /^[A-Za-z0-9][A-Za-z0-9._:/()\[\]-]{0,199}$/.test(value);

function processOptions(env) {
  const environment = { ...env };
  delete environment.CLAUDECODE;
  return { cwd: os.tmpdir(), env: environment, windowsHide: true };
}

export async function fetchClaudeModels(binary, { env = process.env, timeout = 20_000 } = {}) {
  const child = spawn(binary, ["-p", ...streamOptions, "--tools", "", ...isolatedOptions], {
    ...processOptions(env), stdio: ["pipe", "pipe", "ignore"],
  });
  const lines = createInterface({ input: child.stdout, crlfDelay: Infinity });
  const timer = setTimeout(() => child.kill("SIGKILL"), timeout);
  child.on("error", () => lines.close());
  child.stdin.on("error", () => {});
  child.stdin.write(JSON.stringify({
    type: "control_request", request_id: "paper-library-models",
    request: { subtype: "initialize", hooks: null },
  }) + "\n");
  try {
    let size = 0;
    for await (const line of lines) {
      size += Buffer.byteLength(line);
      if (size > 4_000_000) break;
      if (!line.trimStart().startsWith("{")) continue;
      const message = JSON.parse(line);
      const response = message?.response;
      if (message?.type !== "control_response" || response?.request_id !== "paper-library-models") continue;
      const rows = response.response?.models;
      if (response.subtype !== "success" || !Array.isArray(rows)) break;
      const models = new Map();
      for (const row of rows) {
        const id = row?.resolvedModel || row?.value;
        if (!validClaudeModel(id) || id === "default" || row.hidden || models.has(id)) continue;
        const effort = row.supportsEffort !== false && Array.isArray(row.supportedEffortLevels)
          ? [...new Set(row.supportedEffortLevels.filter(validReasoning))] : [];
        const namedRow = row.value === "default"
          ? rows.find(item => item && item.value !== "default" && (item.resolvedModel || item.value) === id)
          : row;
        models.set(id, {
          id,
          displayName: typeof namedRow?.displayName === "string" && namedRow.displayName.trim() ? namedRow.displayName : id,
          reasoningEfforts: effort,
          defaultReasoningEffort: effort.includes(row.defaultEffortLevel) ? row.defaultEffortLevel : "",
        });
      }
      if (models.size) return { version: 1, codexPath: binary, fetchedAt: new Date().toISOString(), models: [...models.values()] };
      break;
    }
    throw new Error("Claude CLI did not return its model list. Check sign-in and update Claude CLI, then try again.");
  } finally {
    clearTimeout(timer);
    lines.close();
    child.stdin.end();
    child.kill("SIGKILL");
  }
}

export async function claudePromptCommand(prompt, schema, { env, model, reasoning, searchEnabled, images = [] }) {
  const tools = searchEnabled ? "WebSearch,WebFetch" : "";
  const args = ["-p", "--tools", tools, "--disallowedTools", "mcp__*", ...isolatedOptions,
    "--json-schema", JSON.stringify(schema)];
  if (tools) args.push("--allowedTools", tools);
  if (model !== "default") args.push("--model", model);
  if (reasoning) args.push("--effort", reasoning);
  if (!images.length) return { args: [...args, "--output-format", "json"], input: prompt, ...processOptions(env) };

  const mediaTypes = { ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png", ".webp": "image/webp", ".gif": "image/gif" };
  const content = [{ type: "text", text: prompt }];
  for (const image of images) {
    const media_type = mediaTypes[path.extname(image).toLowerCase()];
    if (!media_type) throw new Error("An arXiv figure has an unsupported image format.");
    content.push({ type: "image", source: { type: "base64", media_type, data: (await fs.readFile(image)).toString("base64") } });
  }
  const message = { type: "user", message: { role: "user", content }, parent_tool_use_id: null, session_id: "" };
  return { args: [...args, ...streamOptions], input: JSON.stringify(message) + "\n", ...processOptions(env) };
}

export function claudeResult(output, streamed) {
  const lines = streamed ? output.trim().split(/\r?\n/).reverse() : [output];
  for (const line of lines) {
    let payload;
    try { payload = JSON.parse(line); } catch { continue; }
    if (payload?.type !== "result") continue;
    if (payload.is_error || (payload.subtype && payload.subtype !== "success")) {
      throw new Error("Claude could not complete the request. Check Claude CLI sign-in, then try again.");
    }
    const result = payload.structured_output ?? payload.result;
    if (typeof result === "string") return result;
    if (result && typeof result === "object") return JSON.stringify(result);
  }
  throw new Error("Claude did not return a structured response. Update Claude CLI and try again.");
}

async function run(binary, args, env, timeout = 5_000) {
  const { stdout } = await exec(binary, args, { ...processOptions(env), timeout, killSignal: "SIGKILL", maxBuffer: 1024 * 1024 });
  return stdout.trim();
}

async function version(binary, env) {
  return (await run(binary, ["--version"], env)).replace(/\s+\(Claude Code\)$/, "");
}

async function updateSource(binary, env) {
  const real = await fs.realpath(binary);
  const cask = /^(.*)\/Caskroom\/(claude-code(?:@latest)?)\//.exec(real);
  if (cask) {
    return {
      endpoint: "https://formulae.brew.sh/api/cask/" + cask[2] + ".json",
      cask: true, binary: path.join(cask[1], "bin", "brew"), args: ["upgrade", "--cask", cask[2]],
    };
  }
  const directory = env.CLAUDE_CONFIG_DIR || path.join(os.homedir(), ".claude");
  const config = await fs.readFile(path.join(directory, "settings.json"), "utf8").then(JSON.parse).catch(() => null);
  const channel = config?.autoUpdatesChannel === "stable" ? "stable" : "latest";
  return { endpoint: "https://downloads.claude.ai/claude-code-releases/" + channel, binary, args: ["update"] };
}

export async function checkClaudeUpdate(binary, { env = process.env } = {}, fetchRelease = fetch) {
  try {
    const [current, source] = await Promise.all([version(binary, env), updateSource(binary, env)]);
    const response = await fetchRelease(source.endpoint, { signal: AbortSignal.timeout(5_000) });
    if (!response.ok) return null;
    const latest = source.cask ? (await response.json()).version : (await response.text()).trim();
    return typeof latest === "string" && /^\d+\.\d+\.\d+$/.test(latest) && compareVersions(latest, current) > 0
      ? { current, latest } : null;
  } catch {
    return null;
  }
}

export async function installClaudeUpdate(binary, { env = process.env } = {}, fetchRelease = fetch) {
  const available = await checkClaudeUpdate(binary, { env }, fetchRelease);
  if (!available) throw new Error("No Claude CLI update is available. Refresh the model list and try again.");
  const source = await updateSource(binary, env);
  try {
    await run(source.binary, source.args, env, 180_000);
    const installed = await version(binary, env);
    if (compareVersions(installed, available.latest) >= 0) return { version: installed };
  } catch {
    // The CLI installation may require Terminal or elevated filesystem permissions.
  }
  const command = source.cask ? "brew " + source.args.join(" ") : "claude update";
  throw new Error(`Could not update Claude CLI. Run ${command} in Terminal, then refresh the model list.`);
}
