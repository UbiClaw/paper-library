import { randomUUID } from "node:crypto";
import fs from "node:fs/promises";
import path from "node:path";

const idPattern = "(?:[0-9]{4}\\.[0-9]{4,5}|[a-z][a-z0-9.-]*/[0-9]{7})(?:v[1-9][0-9]*)?";
const matchID = (text) => new RegExp("^(" + idPattern + ")$", "i").exec(text)?.[1].toLowerCase();
const arxiv = "https://arxiv.org";
const htmlLimit = 6 * 1024 * 1024;

export function arxivIdentifier(site, file, firstPage = "") {
  try {
    const url = new URL(site);
    if (["http:", "https:"].includes(url.protocol) &&
        ["arxiv.org", "www.arxiv.org", "export.arxiv.org"].includes(url.hostname)) {
      const id = matchID(url.pathname.replace(/^\/(abs|pdf|html)\//, "").replace(/\/$/, "").replace(/\.pdf$/i, ""));
      if (id) return id;
    }
  } catch { /* Continue with the local paper metadata. */ }
  const filenameID = matchID(path.basename(file).replace(/\.pdf$/i, ""));
  if (filenameID) return filenameID;
  const matches = new Set(Array.from(firstPage.matchAll(new RegExp("\\barxiv\\s*:\\s*(" + idPattern + ")(?![a-z0-9./])", "gi")), (match) => match[1].toLowerCase()));
  return matches.size === 1 ? matches.values().next().value : undefined;
}

function attribute(name, markup) {
  return new RegExp("(?:^|\\s)" + name + "\\s*=\\s*([\"'])(.*?)\\1", "is").exec(markup)?.[2];
}

function plainText(html) {
  const entities = { nbsp: " ", lt: "<", gt: ">", quot: '"', apos: "'", amp: "&" };
  return html.replace(/<[^>]+>/gs, "")
    .replace(/&(nbsp|lt|gt|quot|apos|amp);/g, (_, name) => entities[name])
    .replace(/\s+/g, " ").trim();
}

function belongsToPaper(url, id) {
  if (url.origin !== arxiv || url.username || url.password) return false;
  const prefix = "/html/" + id;
  return url.pathname.startsWith(prefix + "/") ||
    (!/v[1-9][0-9]*$/.test(id) && new RegExp("^v[1-9][0-9]*/").test(url.pathname.slice(prefix.length))
      && url.pathname.startsWith(prefix));
}

export function parseArxivFigures(html, page, id) {
  const figures = [];
  for (const [, attrs, body] of html.matchAll(/<figure\b([^>]*)>(.*?)<\/figure\s*>/gis)) {
    const anchor = attribute("id", attrs);
    if (!anchor || !/^[a-z0-9_.:-]{1,96}$/i.test(anchor) ||
        !(attribute("class", attrs) || "").split(/\s+/).includes("ltx_figure")) continue;
    const caption = plainText(/<figcaption\b[^>]*>(.*?)<\/figcaption\s*>/is.exec(body)?.[1] || "");
    if (!caption) continue;
    let best;
    for (const [, tag] of body.matchAll(/<img\b([^>]*)>/gi)) {
      const src = attribute("src", tag);
      if (!src) continue;
      let url;
      try { url = new URL(src.replaceAll("&amp;", "&"), page); } catch { continue; }
      if (!belongsToPaper(url, id) || !/\.(png|jpe?g|webp|gif)$/i.test(url.pathname)) continue;
      const width = Number(attribute("width", tag)) || 0;
      const height = Number(attribute("height", tag)) || 0;
      if ((width && width < 100) || (height && height < 60)) continue;
      const area = width * height;
      if (!best || area > best.area) best = { url, area };
    }
    if (best) {
      const source = new URL(page);
      source.hash = anchor;
      figures.push({ anchor, caption: caption.slice(0, 600), image: best.url.href, source: source.href });
      // Keep the complete list for validation, and bound the prompt separately.
    }
  }
  return figures;
}

async function download(url, type, limit) {
  try {
    const response = await fetch(url, { redirect: "manual", signal: AbortSignal.timeout(6500) });
    if (!response.ok || !type.test(response.headers.get("content-type") || "") ||
        Number(response.headers.get("content-length")) > limit) {
      await response.body?.cancel();
      return undefined;
    }
    const reader = response.body.getReader();
    const chunks = [];
    let length = 0;
    while (true) {
      const { value, done } = await reader.read();
      if (done) return Buffer.concat(chunks);
      length += value.length;
      if (length > limit) {
        await reader.cancel();
        return undefined;
      }
      chunks.push(value);
    }
  } catch {
    return undefined;
  }
}

export async function arxivFigures(id) {
  if (!id || matchID(id) !== id) return [];
  const url = new URL("/html/" + id, arxiv);
  const data = await download(url, /^text[\/]html(\s*;|$)/i, htmlLimit);
  return data ? parseArxivFigures(data.toString("utf8"), url, id) : [];
}

export function figureOptions(figures) {
  return rankFigures(figures).slice(0, 32).map(({ anchor, caption, image }) => ({ anchor, caption, image }));
}

function rankFigures(figures) {
  const method = /\b(architecture|overview|framework|pipeline|workflow|schematic|proposed method|illustrated with)\b/i;
  const results = /\b(main results|key results|overall performance|comparison with)\b/i;
  const supporting = /\b(ablation|sensitivity|hyperparameters)\b/i;
  const score = ({ anchor, caption }) => (method.test(caption) ? 6 : 0)
    + (results.test(caption) ? 4 : 0) - (supporting.test(caption) ? 4 : 0)
    - (/^A\d+\./i.test(anchor) ? 8 : 0);
  return [...figures].sort((a, b) => score(b) - score(a));
}

function downloadFigure(figure) {
  return download(figure.image, /^image[\/](png|jpeg|webp|gif)(\s*;|$)/i, 8 * 1024 * 1024);
}

export async function prepareFigureImages(figures, directory) {
  const shortlist = figures.length <= 8 ? figures : rankFigures(figures).slice(0, 32);
  const results = [];
  // Keep simultaneous arXiv requests low. The files are scoped to the current CLI call.
  for (let index = 0; index < shortlist.length; index += 3) {
    const batch = await Promise.all(shortlist.slice(index, index + 3).map(async (figure, offset) => {
      const bytes = await downloadFigure(figure);
      if (!bytes?.length) return undefined;
      const extension = path.extname(new URL(figure.image).pathname);
      const file = path.join(directory, String(index + offset + 1) + extension);
      await fs.writeFile(file, bytes);
      return { figure, file };
    }));
    results.push(...batch.filter(Boolean));
    if (index + 3 >= 8 && results.length) break;
  }
  return results.slice(0, 8);
}

function selectionPath(root, id) {
  return id && matchID(id) === id ? path.join(root, "Catalog", "arxiv-figures", id.replace("/", "~") + ".json") : undefined;
}

export async function saveArxivFigure(root, id, candidate) {
  const file = selectionPath(root, id);
  if (!file || !candidate || !belongsToPaper(new URL(candidate.image), id)) return false;
  const source = new URL("/html/" + id, arxiv);
  source.hash = candidate.anchor;
  await fs.mkdir(path.dirname(file), { recursive: true });
  const temporary = file + "." + randomUUID();
  try {
    await fs.writeFile(temporary, JSON.stringify({ ...candidate, source: source.href }) + "\n", { flag: "wx" });
    await fs.rename(temporary, file);
  } finally {
    await fs.rm(temporary, { force: true });
  }
  return true;
}
