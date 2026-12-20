// Builds the Lumo legal website: content/*.md → dist/*.html (plain HTML + one CSS file).
// No dependencies, no scripts in the pages, no cookies, no analytics. Run: node build.mjs
import { mkdirSync, readFileSync, rmSync, writeFileSync, copyFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = dirname(fileURLToPath(import.meta.url));
const out = join(root, "dist");
const SITE = "https://lumo.syarix.com";
const EMAIL = "syarixapps@gmail.com";

const pages = [
  { slug: "privacy", file: "privacy.md", nav: "Privacy Policy", description: "How Lumo: AI Photo Editor handles your data and photos." },
  { slug: "terms", file: "terms.md", nav: "Terms of Use", description: "The terms for using Lumo: AI Photo Editor." },
  { slug: "support", file: "support.md", nav: "Support", description: "Help and answers for Lumo: AI Photo Editor." },
];

// ---- Markdown (the subset the content uses: headings, paragraphs, lists, tables, bold, links) ----

const escape = (s) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

function inline(text) {
  let s = escape(text);
  s = s.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_, label, url) => {
    // Links to this site stay on whichever host serves it (preview URL, local preview, the domain).
    const href = url.startsWith(SITE + "/") ? url.slice(SITE.length) : url;
    const external = /^https?:\/\//.test(href);
    return `<a href="${href}"${external ? ' rel="noopener"' : ""}>${label}</a>`;
  });
  s = s.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
  // Bare e-mail address → mailto link (the text itself is unchanged).
  s = s.replace(new RegExp(`(?<![\\w@/:])${EMAIL.replace(/\./g, "\\.")}`, "g"), `<a href="mailto:${EMAIL}">${EMAIL}</a>`);
  return s;
}

const slugify = (s) => s.toLowerCase().replace(/<[^>]+>/g, "").replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
const cells = (line) => line.trim().replace(/^\||\|$/g, "").split("|").map((c) => c.trim());

function markdown(md) {
  const lines = md.replace(/\r\n/g, "\n").split("\n");
  const html = [];
  let title = "";
  let i = 0;
  while (i < lines.length) {
    const line = lines[i];
    if (!line.trim()) { i++; continue; }
    const heading = line.match(/^(#{1,6})\s+(.*)$/);
    if (heading) {
      const level = heading[1].length;
      const text = inline(heading[2]);
      if (level === 1 && !title) title = heading[2];
      html.push(level === 1 ? `<h1>${text}</h1>` : `<h${level} id="${slugify(heading[2])}">${text}</h${level}>`);
      i++;
      continue;
    }
    if (line.trim().startsWith("|")) {
      const rows = [];
      while (i < lines.length && lines[i].trim().startsWith("|")) rows.push(lines[i++]);
      const [head, , ...body] = rows;
      html.push(
        '<div class="table-wrap"><table>' +
          `<thead><tr>${cells(head).map((c) => `<th scope="col">${inline(c)}</th>`).join("")}</tr></thead>` +
          `<tbody>${body.map((r) => `<tr>${cells(r).map((c) => `<td>${inline(c)}</td>`).join("")}</tr>`).join("")}</tbody>` +
          "</table></div>"
      );
      continue;
    }
    if (/^[-*]\s+/.test(line)) {
      const items = [];
      while (i < lines.length && /^[-*]\s+/.test(lines[i])) items.push(lines[i++].replace(/^[-*]\s+/, ""));
      html.push(`<ul>${items.map((t) => `<li>${inline(t)}</li>`).join("")}</ul>`);
      continue;
    }
    const para = [];
    while (i < lines.length && lines[i].trim() && !/^(#{1,6}\s|\||[-*]\s)/.test(lines[i])) para.push(lines[i++].trim());
    html.push(`<p>${inline(para.join(" "))}</p>`);
  }
  return { title, body: html.join("\n") };
}

// ---- Layout ----

function layout({ title, description, path, main, bodyClass = "" }) {
  const links = pages
    .map((p) => `<a href="/${p.slug}"${path === "/" + p.slug ? ' aria-current="page"' : ""}>${p.nav}</a>`)
    .join("\n        ");
  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
  <title>${escape(title)}</title>
  <meta name="description" content="${escape(description)}">
  <meta name="color-scheme" content="dark">
  <meta name="theme-color" content="#050506">
  <link rel="canonical" href="${SITE}${path === "/" ? "" : path}">
  <link rel="icon" href="/favicon.svg" type="image/svg+xml">
  <link rel="stylesheet" href="/style.css">
</head>
<body${bodyClass ? ` class="${bodyClass}"` : ""}>
  <header class="site-header">
    <a class="wordmark" href="/">Lumo</a>
  </header>
  <main>
${main}
  </main>
  <footer class="site-footer">
    <nav aria-label="Legal">
        ${links}
    </nav>
    <p>© 2026 Haider Ali · <a href="mailto:${EMAIL}">${EMAIL}</a></p>
  </footer>
</body>
</html>
`;
}

// ---- Build ----

rmSync(out, { recursive: true, force: true });
mkdirSync(out, { recursive: true });
copyFileSync(join(root, "static", "style.css"), join(out, "style.css"));
copyFileSync(join(root, "static", "favicon.svg"), join(out, "favicon.svg"));

for (const page of pages) {
  const { title, body } = markdown(readFileSync(join(root, "content", page.file), "utf8"));
  writeFileSync(
    join(out, `${page.slug}.html`),
    layout({ title: `${title} · Lumo`, description: page.description, path: `/${page.slug}`, main: `<article class="doc">\n${body}\n</article>` })
  );
}

const landing = `<section class="hero">
  <img class="app-mark" src="/favicon.svg" alt="" width="72" height="72">
  <h1>Lumo: AI Photo Editor</h1>
  <p class="tagline">Turn your photos into AI looks, and edit them with free on-device filters, adjustments and beautify tools.</p>
  <span class="badge">App Store — coming soon</span>
  <nav class="page-links" aria-label="Pages">
${pages.map((p) => `    <a class="page-link" href="/${p.slug}">${p.nav}<span aria-hidden="true">→</span></a>`).join("\n")}
  </nav>
</section>`;
writeFileSync(
  join(out, "index.html"),
  layout({ title: "Lumo: AI Photo Editor", description: "Lumo: AI Photo Editor for iPhone. Privacy Policy, Terms of Use and Support.", path: "/", main: landing, bodyClass: "home" })
);

writeFileSync(
  join(out, "404.html"),
  layout({ title: "Page not found · Lumo", description: "Page not found.", path: "/404", main: `<section class="hero"><h1>Page not found</h1><p class="tagline"><a href="/">Back to Lumo</a></p></section>`, bodyClass: "home" })
);

console.log(`Built ${pages.length + 2} pages into dist/`);
