import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";

const script = fileURLToPath(new URL("../../Sources/PaperLibrary/Resources/LibrarySeed/Automation/paper-organizer.mjs", import.meta.url));

test("organizer preserves unknown metadata when normalizing a recovered catalog", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "paper-library-recovered-"));
  try {
    fs.mkdirSync(path.join(root, "Papers", "Systems"), { recursive: true });
    fs.mkdirSync(path.join(root, "Catalog"));
    const catalog = path.join(root, "Catalog", "papers.csv");
    const headers = "category,subcategory,venue,year,track,workshop,presentation,title,authors,affiliation,summary,novelty,site,added_at,file\n";
    const record = '"Systems","","",,"","","","Recovered Title","","","Personal note","","","2026-11-01","Papers/Systems/original.pdf"\n';
    fs.writeFileSync(catalog, headers + record);
    fs.writeFileSync(path.join(root, "Papers", "Systems", "original.pdf"), "original PDF bytes");
    const normalize = () => spawnSync(process.execPath, [script, "normalize", "--root", root], { encoding: "utf8" });
    const result = normalize();
    assert.equal(result.status, 0, result.stderr);
    assert.equal(fs.readFileSync(catalog, "utf8"), headers + record.replace("original.pdf", "Recovered Title.pdf"));
    assert.equal(fs.readFileSync(path.join(root, "Papers", "Systems", "Recovered Title.pdf"), "utf8"), "original PDF bytes");
    assert.equal(normalize().status, 0);
    assert.equal(fs.readFileSync(catalog, "utf8").split("\n").length, 3);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

function normalizationFixture(records) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "paper-library-normalize-"));
  fs.mkdirSync(path.join(root, "Papers", "Systems"), { recursive: true });
  fs.mkdirSync(path.join(root, "Catalog"));
  const headers = "category,subcategory,venue,year,track,workshop,presentation,title,authors,affiliation,summary,novelty,site,added_at,file\n";
  const rows = records.map(({ title, name }) =>
    `"Systems","","",,"","","","${title}","","","","","","2026-11-01","Papers/Systems/${name}"\n`
  ).join("");
  const catalog = path.join(root, "Catalog", "papers.csv");
  fs.writeFileSync(catalog, headers + rows);
  return { root, catalog, originalCatalog: headers + rows };
}

test("Finish Setup succeeds and can be repeated without renaming existing PDFs", () => {
  const { root, catalog, originalCatalog } = normalizationFixture([{ title: "New Title", name: "Original Title.pdf" }]);
  try {
    const paper = path.join(root, "Papers", "Systems", "Original Title.pdf");
    fs.writeFileSync(paper, "existing PDF contents");
    fs.mkdirSync(path.join(root, "Automation"));
    fs.writeFileSync(path.join(root, "Automation", "PAPER_ORGANIZER.md"), "Test organizer instructions");
    const mockModels = new URL("../ModelCatalogChecks/mock-app-server.mjs", import.meta.url).href;
    const codex = path.join(root, "mock-codex.mjs");
    fs.writeFileSync(codex, `#!${process.execPath}\nif (process.argv[2] === "app-server") { process.argv[2] = "normal"; await import(${JSON.stringify(mockModels)}); } else { console.log("Codex test CLI is ready"); }\n`, { mode: 0o700 });
    // Scope runtime files and device identity to this fixture, including on macOS.
    const runner = path.join(root, "install-fixture.mjs");
    fs.writeFileSync(runner, `import os from "node:os"; os.homedir = () => ${JSON.stringify(root)}; await import(${JSON.stringify(new URL("../../Sources/PaperLibrary/Resources/LibrarySeed/Automation/paper-organizer.mjs", import.meta.url).href)});`);
    for (let attempt = 0; attempt < 2; attempt += 1) {
      const result = spawnSync(process.execPath, [runner, "install", "--root", root, "--codex", codex], { encoding: "utf8", timeout: 15000 });
      assert.equal(result.status, 0, result.stderr);
      assert.match(result.stdout, /Configured Paper Organizer/);
      assert.equal(fs.readFileSync(catalog, "utf8"), originalCatalog);
      assert.equal(fs.readFileSync(paper, "utf8"), "existing PDF contents");
      assert.deepEqual(fs.readdirSync(path.dirname(paper)), ["Original Title.pdf"]);
      const settings = JSON.parse(fs.readFileSync(path.join(root, "Catalog", "organizer-settings.json"), "utf8"));
      assert.equal(settings.model, "gpt-6.2-sol");
      assert.equal(settings.reasoning, "low");
    }
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("setup normalization preserves a case-insensitive alias of the same PDF", () => {
  const { root, catalog, originalCatalog } = normalizationFixture([{ title: "Medusa", name: "MEDUSA.pdf" }]);
  try {
    const source = path.join(root, "Papers", "Systems", "MEDUSA.pdf");
    const alias = path.join(root, "Papers", "Systems", "Medusa.pdf");
    fs.writeFileSync(source, "original PDF");
    // On case-sensitive test volumes, make the same-file alias explicit.
    if (!fs.existsSync(alias)) fs.linkSync(source, alias);
    const inode = fs.statSync(source).ino;
    for (let attempt = 0; attempt < 2; attempt += 1) {
      const result = spawnSync(process.execPath, [script, "normalize", "--root", root], { encoding: "utf8" });
      assert.equal(result.status, 0, result.stderr);
      assert.equal(fs.readFileSync(catalog, "utf8"), originalCatalog);
      assert.equal(fs.statSync(source).ino, inode);
      assert.equal(fs.readFileSync(alias, "utf8"), "original PDF");
    }
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("setup normalization keeps two papers with the same title at their existing paths", () => {
  const { root, catalog, originalCatalog } = normalizationFixture([
    { title: "Shared Title", name: "first.pdf" },
    { title: "Shared Title", name: "second.pdf" },
  ]);
  try {
    fs.writeFileSync(path.join(root, "Papers", "Systems", "first.pdf"), "first PDF");
    fs.writeFileSync(path.join(root, "Papers", "Systems", "second.pdf"), "second PDF");
    const result = spawnSync(process.execPath, [script, "normalize", "--root", root], { encoding: "utf8" });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(fs.readFileSync(catalog, "utf8"), originalCatalog);
    assert.equal(fs.readFileSync(path.join(root, "Papers", "Systems", "first.pdf"), "utf8"), "first PDF");
    assert.equal(fs.readFileSync(path.join(root, "Papers", "Systems", "second.pdf"), "utf8"), "second PDF");
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("setup normalization does not overwrite or adopt an unlisted destination PDF", () => {
  const { root, catalog, originalCatalog } = normalizationFixture([{ title: "Existing", name: "source.pdf" }]);
  try {
    fs.writeFileSync(path.join(root, "Papers", "Systems", "source.pdf"), "catalog PDF");
    fs.writeFileSync(path.join(root, "Papers", "Systems", "Existing.pdf"), "unlisted PDF");
    const result = spawnSync(process.execPath, [script, "normalize", "--root", root], { encoding: "utf8" });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(fs.readFileSync(catalog, "utf8"), originalCatalog);
    assert.equal(fs.readFileSync(path.join(root, "Papers", "Systems", "source.pdf"), "utf8"), "catalog PDF");
    assert.equal(fs.readFileSync(path.join(root, "Papers", "Systems", "Existing.pdf"), "utf8"), "unlisted PDF");
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

function place(root, from, to) {
  return spawnSync(process.execPath, [script, "place", "--root", root, "--file", from, "--to", to], {
    encoding: "utf8",
  });
}

test("places a waiting PDF at its final title in one move", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "paper-library-move-"));
  try {
    fs.mkdirSync(path.join(root, "Waiting"));
    fs.mkdirSync(path.join(root, "Papers"));
    const source = path.join(root, "Waiting", "2603.04733v3.pdf");
    const filename = "FOZO; Forward-Only Zeroth-Order Prompt Optimization.pdf";
    for (const separator of [":", " :", "："]) {
      const result = spawnSync(process.execPath, [
        script, "sanitize", "--root", root,
        "--title", "FOZO" + separator + " Forward-Only Zeroth-Order Prompt Optimization",
      ], { encoding: "utf8" });
      assert.equal(result.status, 0, result.stderr);
      assert.equal(result.stdout.trim(), filename);
    }
    const relative = "Papers/Computer Vision/" + filename;
    const destination = path.join(root, ...relative.split("/"));
    fs.writeFileSync(source, "%PDF-1.4 fixture");

    const result = place(root, "Waiting/2603.04733v3.pdf", relative);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(JSON.parse(result.stdout).moved, relative);
    assert.equal(fs.existsSync(source), false);
    assert.equal(fs.readFileSync(destination, "utf8"), "%PDF-1.4 fixture");
    assert.deepEqual(fs.readdirSync(path.dirname(destination)), [path.basename(destination)]);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("a destination collision never deletes or renames the source", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "paper-library-move-"));
  try {
    fs.mkdirSync(path.join(root, "Waiting"));
    fs.mkdirSync(path.join(root, "Papers", "Systems"), { recursive: true });
    const source = path.join(root, "Waiting", "original.pdf");
    const destination = path.join(root, "Papers", "Systems", "Final.pdf");
    fs.writeFileSync(source, "source");
    fs.writeFileSync(destination, "existing");

    const result = place(root, "Waiting/original.pdf", "Papers/Systems/Final.pdf");
    assert.notEqual(result.status, 0);
    assert.equal(fs.readFileSync(source, "utf8"), "source");
    assert.equal(fs.readFileSync(destination, "utf8"), "existing");
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("reclassifies an existing PDF directly and rejects paths outside Papers", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "paper-library-move-"));
  try {
    const sourceDirectory = path.join(root, "Papers", "Language Models");
    fs.mkdirSync(sourceDirectory, { recursive: true });
    const source = path.join(sourceDirectory, "Paper.pdf");
    const relative = "Papers/Specdec/Speculative Decoding/Paper.pdf";
    fs.writeFileSync(source, "paper bytes");

    const outside = place(root, "Papers/Language Models/Paper.pdf", "../outside.pdf");
    assert.notEqual(outside.status, 0);
    assert.equal(fs.existsSync(source), true);

    const result = place(root, "Papers/Language Models/Paper.pdf", relative);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(fs.existsSync(source), false);
    assert.equal(fs.readFileSync(path.join(root, ...relative.split("/")), "utf8"), "paper bytes");
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("moves through the managed Papers link and blocks nested links outside it", () => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), "paper-library-public-move-"));
  try {
    const root = path.join(base, "Application Support");
    const documents = path.join(base, "Documents", "Papers");
    fs.mkdirSync(path.join(root, "Waiting"), { recursive: true });
    fs.mkdirSync(documents, { recursive: true });
    fs.symlinkSync(documents, path.join(root, "Papers"), "dir");
    fs.writeFileSync(path.join(root, "Waiting", "arxiv.pdf"), "original PDF bytes");

    const result = place(root, "Waiting/arxiv.pdf", "Papers/Systems/Final.pdf");
    assert.equal(result.status, 0, result.stderr);
    assert.equal(JSON.parse(result.stdout).moved, "Papers/Systems/Final.pdf");
    assert.equal(fs.readFileSync(path.join(documents, "Systems", "Final.pdf"), "utf8"), "original PDF bytes");

    const outside = path.join(base, "outside");
    fs.mkdirSync(outside);
    fs.symlinkSync(outside, path.join(documents, "Escape"), "dir");
    fs.writeFileSync(path.join(root, "Waiting", "blocked.pdf"), "preserved");
    const blocked = place(root, "Waiting/blocked.pdf", "Papers/Escape/New/Blocked.pdf");
    assert.notEqual(blocked.status, 0);
    assert.equal(fs.existsSync(path.join(root, "Waiting", "blocked.pdf")), true);
    assert.deepEqual(fs.readdirSync(outside), []);
  } finally {
    fs.rmSync(base, { recursive: true, force: true });
  }
});

test("summarization completes metadata and saves an available arXiv figure without renaming PDFs", { skip: process.platform !== "darwin" }, () => {
  const { root, catalog, originalCatalog } = normalizationFixture([
    { title: "Catalog title", name: "original-name.pdf" },
    { title: "Missing PDF", name: "missing.pdf" },
    { title: "Keep this entry", name: "unselected.pdf" },
  ]);
  try {
    const content = "BT /F1 12 Tf 20 60 Td (Sample paper about speculative decoding) Tj ET";
    const objects = [
      "<< /Type /Catalog /Pages 2 0 R >>",
      "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
      "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 340 100] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
      "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
      `<< /Length ${content.length} >>\nstream\n${content}\nendstream`,
    ];
    let pdf = "%PDF-1.4\n";
    const offsets = objects.map((object, index) => {
      const offset = pdf.length;
      pdf += `${index + 1} 0 obj\n${object}\nendobj\n`;
      return offset;
    });
    const xref = pdf.length;
    pdf += "xref\n0 6\n0000000000 65535 f \n" + offsets.map((offset) => `${String(offset).padStart(10, "0")} 00000 n \n`).join("");
    pdf += `trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
    const name = path.join(root, "Papers", "Systems", "original-name.pdf");
    fs.writeFileSync(name, pdf);

    const site = "https://arxiv.org/abs/2406.11903v1";
    const catalogWithSite = originalCatalog.replace('"Catalog title","","","","","","2026', '"Catalog title","","","","","' + site + '","2026');
    assert.notEqual(catalogWithSite, originalCatalog);
    fs.writeFileSync(catalog, catalogWithSite);
    const automation = path.join(root, "Automation");
    fs.mkdirSync(automation);
    fs.writeFileSync(path.join(automation, "PAPER_ORGANIZER.md"), "");
    fs.copyFileSync(path.join(path.dirname(script), "paper-summary-schema.json"), path.join(automation, "paper-summary-schema.json"));
    const codex = path.join(root, "fake-codex.mjs");
    fs.writeFileSync(codex, `#!${process.execPath}
import fs from "node:fs";
const input = fs.readFileSync(0, "utf8");
const schema = JSON.parse(fs.readFileSync(process.argv[process.argv.indexOf("--output-schema") + 1], "utf8"));
if (schema.properties.figure_anchor.enum) {
  if (schema.properties.figure_anchor.enum.join(",") !== "F1,F2" ||
      !input.includes('"image":1,"anchor":"F1"') || process.argv.includes("--search") ||
      !process.argv.includes("--image")) process.exit(15);
  console.log(JSON.stringify({ figure_anchor: process.env.PAPER_QA_RETRY_ANCHOR ?? "F1" }));
  process.exit(0);
}
if (!input.includes("speculative decoding") || process.argv.at(-1) !== "-") process.exit(9);
if (!input.includes(process.env.PAPER_QA_EXPECTED_PROMPT)) process.exit(11);
if (!input.includes("PDF title page") || !input.includes('"title":"Catalog title"')) process.exit(12);
const expectSearch = process.env.PAPER_QA_ANCHOR === undefined &&
  (process.env.PAPER_QA_NO_HTML !== "1" || !!process.env.PAPER_QA_PRESENTATION);
if (process.argv.includes("--search") !== expectSearch) process.exit(13);
if (process.env.PAPER_QA_PRESENTATION && !input.includes("official final program confirms separate oral selection")) process.exit(14);
const images = process.argv.flatMap((arg, index) => arg === "--image" ? [process.argv[index + 1]] : []);
const noHTML = process.env.PAPER_QA_NO_HTML === "1";
if (noHTML ? images.length !== 0 : images.length !== 2 || !input.includes('"image":2,"anchor":"F2"') ||
    fs.readFileSync(images[1], "utf8") !== "original arXiv image 2") process.exit(10);
console.log(JSON.stringify({
  authors: "Author A; Author B", affiliation: process.env.PAPER_QA_MISSING_AFFILIATION ? "" : "Test University",
  venue: "arXiv", year: "2024", track: "", workshop: "", presentation: process.env.PAPER_QA_PRESENTATION || "Preprint", site: "",
  problem: "A concrete problem", approach: "A specific approach", novelty: "New contribution", figure_anchor: noHTML ? "" : process.env.PAPER_QA_ANCHOR ?? "F2",
}));
`, { mode: 0o700 });
    const runner = path.join(root, "runner.mjs");
    const organizerURL = new URL("../../Sources/PaperLibrary/Resources/LibrarySeed/Automation/paper-organizer.mjs", import.meta.url).href;
    const html = '<figure id="F1" class="ltx_figure"><img src="/html/2406.11903v1/first.png"><figcaption>First figure</figcaption></figure>'
      + '<figure id="F2" class="ltx_figure"><img src="/html/2406.11903v1/second.png"><figcaption>Overview of the method</figcaption></figure>'
      + '<figure id="F3" class="ltx_figure"><img src="https://example.com/remote.png"><figcaption>External image</figcaption></figure>';
    fs.writeFileSync(runner, `import os from "node:os";
os.homedir = () => ${JSON.stringify(root)};
os.tmpdir = () => ${JSON.stringify(root)};
globalThis.fetch = async (value) => {
  const url = new URL(value);
  if (url.origin !== "https://arxiv.org") throw new Error("unexpected image host");
  if (process.env.PAPER_QA_NO_HTML === "1") return new Response("", { status: 404 });
  if (url.pathname.endsWith(".png")) {
    return new Response(url.pathname.endsWith("second.png") ? "original arXiv image 2" : "original arXiv image 1",
                        { headers: { "content-type": "image/png" } });
  }
  return new Response(${JSON.stringify(html)}, { headers: { "content-type": "text/html" } });
};
await import(${JSON.stringify(organizerURL)});
`);
    const overrides = path.join(root, "Catalog", "prompt-overrides.json");
    fs.writeFileSync(overrides, JSON.stringify({ summary: "Custom prompt in {language}", editor: "Separate editor prompt" }));
    const runCodex = (files, env) => {
      const result = spawnSync(process.execPath, [runner, "summarize", "--root", root, "--codex", codex], {
        input: JSON.stringify(files), encoding: "utf8", timeout: 15000,
        env: { ...process.env, PAPER_QA_EXPECTED_PROMPT: "Custom prompt in English", ...env },
      });
      assert.equal(result.status, 0, result.stderr);
      return JSON.parse(result.stdout);
    };
    const target = "Papers/Systems/original-name.pdf";
    const incomplete = runCodex([target], { PAPER_QA_MISSING_AFFILIATION: "1" });
    assert.equal(incomplete.updatedCount, 0);
    assert.match(incomplete.failures[0], /Could not verify affiliation/);
    assert.equal(fs.readFileSync(catalog, "utf8"), catalogWithSite);
    const output = runCodex(["Papers/Systems/missing.pdf", target]);
    assert.equal(output.updatedCount, 1);
    assert.equal(output.failures.length, 1);
    assert.match(output.failures[0], /Missing PDF/);
    const expected = catalogWithSite.replace(
      '"Systems","","",,"","","","Catalog title","","","","","',
      '"Systems","","arXiv",2024,"","","Preprint","Catalog title","Author A; Author B","Test University","Problem: A concrete problem Approach: A specific approach","New contribution","',
    );
    assert.notEqual(expected, catalogWithSite);
    assert.equal(fs.readFileSync(catalog, "utf8"), expected);
    const selectionFile = path.join(root, "Catalog", "arxiv-figures", "2406.11903v1.json");
    const choice = JSON.parse(fs.readFileSync(selectionFile, "utf8"));
    assert.equal(choice.anchor, "F2");
    assert.equal(choice.image, "https://arxiv.org/html/2406.11903v1/second.png");
    assert.equal(choice.source, "https://arxiv.org/html/2406.11903v1#F2");
    for (const anchor of ["", "invalid anchor"]) {
      fs.unlinkSync(selectionFile);
      assert.equal(runCodex([target], { PAPER_QA_ANCHOR: anchor }).updatedCount, 1);
      assert.equal(JSON.parse(fs.readFileSync(selectionFile, "utf8")).anchor, "F1");
    }
    const rejected = runCodex([target], { PAPER_QA_ANCHOR: "", PAPER_QA_RETRY_ANCHOR: "invalid anchor" });
    assert.equal(rejected.updatedCount, 0);
    assert.match(rejected.failures[0], /Codex did not select a valid key figure/);
    assert.equal(JSON.parse(fs.readFileSync(selectionFile, "utf8")).anchor, "F1");
    assert.equal(fs.readdirSync(root).some((entry) => entry.startsWith("paper-arxiv-")), false);
    assert.equal(fs.readFileSync(name, "utf8"), pdf);
    fs.unlinkSync(overrides);
    const restored = runCodex([target], {
      PAPER_QA_EXPECTED_PROMPT: "Summarize this research paper", PAPER_QA_NO_HTML: "1",
    });
    assert.equal(restored.updatedCount, 1);
    assert.deepEqual(restored.failures, []);
    assert.equal(fs.readFileSync(catalog, "utf8"), expected);
    assert.equal(JSON.parse(fs.readFileSync(selectionFile, "utf8")).anchor, "F1");

    const ordinaryOral = expected.replace('"arXiv",2024,"","","Preprint","Catalog title"',
                                         '"ICML",2024,"Main","","Oral","Catalog title"');
    assert.notEqual(ordinaryOral, expected);
    fs.writeFileSync(catalog, ordinaryOral);
    for (const presentation of ["Oral", "Selected Oral"]) {
      const refreshed = runCodex([target], {
        PAPER_QA_EXPECTED_PROMPT: "Summarize this research paper", PAPER_QA_NO_HTML: "1",
        PAPER_QA_PRESENTATION: presentation,
      });
      assert.equal(refreshed.updatedCount, 1);
      assert.deepEqual(refreshed.failures, []);
      assert.equal(fs.readFileSync(catalog, "utf8"), ordinaryOral.replace(',"Oral","Catalog title"', `,"${presentation}","Catalog title"`));
    }
    fs.writeFileSync(catalog, expected);

    const claude = path.join(root, "fake-claude.mjs");
    fs.copyFileSync(path.join(path.dirname(script), "library-command-schema.json"), path.join(automation, "library-command-schema.json"));
    fs.writeFileSync(claude, `#!${process.execPath}
import fs from "node:fs";
import readline from "node:readline";
const args = process.argv.slice(2);
const value = flag => args[args.indexOf(flag) + 1];
if (args.join(" ") === "auth status") process.exit(0);
if (!args.includes("--json-schema")) {
  const lines = readline.createInterface({input: process.stdin});
  lines.once("line", line => {
    const msg = JSON.parse(line);
    if (msg.type !== "control_request" || msg.request.subtype !== "initialize") process.exit(21);
    console.log(JSON.stringify({type:"control_response",response:{subtype:"success",request_id:msg.request_id,response:{models:[
      {value:"default",resolvedModel:"claude-fake",supportsEffort:true,supportedEffortLevels:["high"]},
      {value:"sonnet",resolvedModel:"claude-fake",displayName:"Sonnet Test",supportsEffort:true,supportedEffortLevels:["high"]},
      {value:"haiku",supportsEffort:false},
    ]}}}));
  });
} else {
  if (value("--model") !== "claude-fake" || value("--effort") !== "high") process.exit(22);
  const input = fs.readFileSync(0, "utf8");
  const schema = JSON.parse(value("--json-schema"));
  let response;
  if (schema.properties.problem) {
    if (value("--tools") !== "" || value("--input-format") !== "stream-json") process.exit(23);
    const {message} = JSON.parse(input);
    const [text, , image] = message.content;
    if (!text.text.includes("speculative decoding") || message.content.length !== 3 ||
        Buffer.from(image.source.data, "base64").toString() !== "original arXiv image 2") process.exit(24);
    response = {authors:"Other Author",affiliation:"Other University",venue:"arXiv",year:"2024",track:"",workshop:"",
      presentation:"Preprint",site:"",problem:"Claude problem",approach:"Claude approach",novelty:"Claude novelty",figure_anchor:""};
    console.log(JSON.stringify({type:"assistant",message:{content:[]}}));
  } else if (schema.properties.figure_anchor?.enum) {
    const {message} = JSON.parse(input);
    if (value("--tools") !== "" || schema.properties.figure_anchor.enum.join(",") !== "F1,F2" || message.content.length !== 3) process.exit(27);
    response = {figure_anchor:"F2"};
    console.log(JSON.stringify({type:"assistant",message:{content:[]}}));
  } else if (schema.properties.updates) {
    if (!input.includes("QA editor prompt") || !input.includes("Catalog title") || value("--tools") !== "WebSearch,WebFetch") process.exit(25);
    response = {summary:"Updated authors",updates:[{file:"Papers/Systems/original-name.pdf",reason:"Requested correction",changes:[{field:"authors",value:"Claude Author"}]}]};
  } else {
    if (!input.includes("distinct waiting paper") || !input.includes("regular MobiSys or OSDI sessions") ||
        !schema.properties.presentation.enum.includes("Selected Oral") || value("--tools") !== "WebSearch,WebFetch") process.exit(26);
    response = {is_paper:true,category:"Systems",subcategory:"",venue:"arXiv",year:"2026",track:"",workshop:"",
      presentation:"Preprint",title:"Claude Intake",authors:"Paper Author",affiliation:"",
      summary:"Problem: Intake problem Approach: Intake approach",novelty:"Intake novelty",site:"",figure_anchor:""};
  }
  console.log(JSON.stringify({type:"result",subtype:"success",is_error:false,structured_output:response}));
}
`, { mode: 0o700 });
    const runClaude = (command, args = [], input) => {
      const result = spawnSync(process.execPath, [runner, command, "--root", root, ...args], {
        encoding: "utf8", input, timeout: 18000,
      });
      assert.equal(result.status, 0, result.stderr);
      return result.stdout;
    };
    fs.writeFileSync(path.join(root, "Papers", "Systems", "missing.pdf"), "restored fixture");
    fs.writeFileSync(path.join(root, "Papers", "Systems", "unselected.pdf"), "unselected fixture");
    runClaude("install", ["--provider", "claude", "--claude", claude]);
    const modelList = JSON.parse(runClaude("models"));
    assert.deepEqual(modelList.models.map(({ id, displayName, reasoningEfforts }) => [id, displayName, reasoningEfforts]),
      [["claude-fake", "Sonnet Test", ["high"]], ["haiku", "haiku", []]]);
    const settings = path.join(root, "Catalog", "organizer-settings.json");
    const preferences = JSON.parse(fs.readFileSync(settings, "utf8"));
    assert.deepEqual([preferences.provider, preferences.model, preferences.reasoning], ["claude", "gpt-6.2-sol", "low"]);
    fs.writeFileSync(settings, JSON.stringify({ ...preferences, claudeModel: "claude-fake", claudeReasoning: "high" }));
    fs.writeFileSync(overrides, JSON.stringify({ editor: "QA editor prompt" }));
    const selectedPaper = JSON.stringify(["Papers/Systems/original-name.pdf"]);
    assert.equal(JSON.parse(runClaude("summarize", [], selectedPaper)).updatedCount, 1);
    assert.equal(JSON.parse(fs.readFileSync(selectionFile, "utf8")).anchor, "F2");
    assert.match(fs.readFileSync(catalog, "utf8"), /Claude problem Approach: Claude approach/);
    assert.match(fs.readFileSync(catalog, "utf8"), /"Author A; Author B","Test University"/);
    assert.equal(JSON.parse(runClaude("instruct", [], "Correct the author")).updatedCount, 1);
    assert.match(fs.readFileSync(catalog, "utf8"), /Claude Author/);
    // Keep the PDF xref offsets stable by replacing with a string of the same length.
    const sourceText = "Sample paper about speculative decoding";
    const waitingText = "A distinct waiting paper".padEnd(sourceText.length, " ");
    const waitingPDF = path.join(root, "Waiting", "incoming.pdf");
    fs.writeFileSync(waitingPDF, pdf.replace(sourceText, waitingText));
    runClaude("run");
    assert.equal(fs.existsSync(waitingPDF), false);
    assert.equal(fs.readFileSync(path.join(root, "Papers", "Systems", "Claude Intake.pdf"), "utf8"), pdf.replace(sourceText, waitingText));
    assert.match(fs.readFileSync(catalog, "utf8"), /"Claude Intake","Paper Author"/);
    const completed = JSON.parse(fs.readFileSync(path.join(root, "Catalog", "runtime-status.json"), "utf8"));
    assert.equal(completed.phase, "idle");
    assert.equal(completed.provider, "claude");

  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
