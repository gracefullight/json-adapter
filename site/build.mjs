import {
  copyFileSync,
  existsSync,
  mkdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHighlighter } from '@tanstack/highlight/core';
import { csharp } from '@tanstack/highlight/languages/csharp';
import { html } from '@tanstack/highlight/languages/html';
import { java } from '@tanstack/highlight/languages/java';
import { js } from '@tanstack/highlight/languages/js';
import { json } from '@tanstack/highlight/languages/json';
import { php } from '@tanstack/highlight/languages/php';
import { createThemeCss } from '@tanstack/highlight/theme';
import { githubDarkTheme } from '@tanstack/highlight/themes/github-dark';
import { githubLightTheme } from '@tanstack/highlight/themes/github-light';
import { build } from 'esbuild';
import { jsp } from './highlight/jsp.ts';
import { vbscript } from './highlight/vbscript.ts';
import { renderPage, setHighlighter } from './render.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..');
const outDir = join(root, 'site-dist');
const basePath = process.env.SITE_BASE_PATH || '/json-adapter/';

// The library build emits the IIFE bundle as dist/json-adapter.js (the
// name package.json declares). Ship it in the site under the same name.
const clientBundle = join(root, 'dist', 'json-adapter.js');
if (!existsSync(clientBundle)) {
  throw new Error('Missing dist/json-adapter.js — run `npm run build` first.');
}

// content.ts -> content.json for the renderer (both locales, one file).
await build({
  entryPoints: [join(here, 'content.ts')],
  bundle: true,
  format: 'esm',
  outfile: join(here, 'content.mjs'),
  logLevel: 'warning',
});
const contentModule = await import('./content.mjs');
writeFileSync(
  join(here, 'content.json'),
  JSON.stringify({ en: contentModule.en, ko: contentModule.ko }, null, 2),
);

rmSync(outDir, { recursive: true, force: true });
mkdirSync(join(outDir, 'assets'), { recursive: true });

// Highlight static snippets at build time so the published HTML already
// carries the token markup and needs no browser JavaScript for them.
// Language choices: the editable examples are JavaScript (js); the server
// page shows php and csharp (shipped), a JSP config through the site's
// own jsp definition (JSON-shaped excerpt, embedded json/java/html),
// and Classic ASP through the site's own vbscript definition. The
// browser bundle registers only http+json (site/highlight.ts) for the
// dynamic Run panels.
const highlighter = createHighlighter({
  languages: [js, json, php, csharp, html, java, jsp, vbscript],
});
setHighlighter(highlighter);

// Every snippet on the site must highlight: fail the build if a code
// block asks for a language with no registration (the library would
// otherwise silently fall back to escaped plaintext), or renders no
// token at all.
const REQUIRED_LANGUAGES = ['js', 'php', 'csharp', 'jsp', 'vbscript'];
for (const lang of REQUIRED_LANGUAGES) {
  if (!highlighter.listLanguages().includes(lang)) {
    throw new Error(
      'site build: snippet language "' +
        lang +
        '" is not registered with the highlighter',
    );
  }
}
function assertHighlighted(code, lang, where) {
  if (!code || !lang) {
    throw new Error('site build: ' + where + ' has no code language');
  }
  if (!highlighter.listLanguages().includes(lang)) {
    throw new Error(
      'site build: ' +
        where +
        ' uses unregistered language "' +
        lang +
        '" — register it in site/build.mjs',
    );
  }
  const result = highlighter.highlight(code, { lang });
  if (!result.tokens.some((token) => token.className)) {
    throw new Error(
      'site build: ' + where + ' (' + lang + ') produced no highlighted tokens',
    );
  }
  return result;
}

const css = readFileSync(join(here, 'assets', 'site.css'), 'utf8');
writeFileSync(join(outDir, 'assets', 'site.css'), css);

// TanStack theme variables: light on :root, dark under the site's
// prefers-color-scheme media query (the site has no manual toggle).
// createThemeCss emits one selector rule per theme, so the dark rule
// gets a :root selector that the media query then scopes.
const darkRule = createThemeCss({
  themes: [{ selector: ':root', theme: githubDarkTheme }],
  includeBaseStyles: false,
});
const themeCss =
  createThemeCss({ light: githubLightTheme, includeBaseStyles: true }) +
  '\n\n@media (prefers-color-scheme: dark) {\n' +
  darkRule
    .split('\n')
    .map((line) => '  ' + line)
    .join('\n') +
  '\n}\n';
writeFileSync(join(outDir, 'assets', 'highlight.css'), themeCss);
copyFileSync(clientBundle, join(outDir, 'assets', 'json-adapter.js'));

const result = await build({
  entryPoints: [join(here, 'browser.ts')],
  bundle: true,
  format: 'iife',
  target: 'es2017',
  outfile: join(outDir, 'assets', 'site.js'),
  logLevel: 'warning',
});
if (result.errors.length > 0) {
  throw new Error('site bundle failed: ' + JSON.stringify(result.errors));
}

const pages = [
  'index',
  'setup',
  'read',
  'filters',
  'paging',
  'write',
  'batch',
  'idempotency',
  'uploads',
  'errors',
  'server',
];

const header = [
  '<a class="brand" href="' + basePath + '">JsonAdapter</a>',
  '<nav aria-label="Language">',
  '<a href="' + basePath + '">English</a>',
  '<a href="' + basePath + 'ko/">한국어</a>',
  '</nav>',
].join('\n');

const allContent = { en: contentModule.en, ko: contentModule.ko };
for (const locale of ['en', 'ko']) {
  for (const [key, code] of Object.entries(allContent[locale].examples)) {
    assertHighlighted(code, 'js', locale + ' example "' + key + '"');
  }
}
for (const locale of ['en', 'ko']) {
  const side = allContent[locale].serverSide;
  assertHighlighted(side.php, 'php', locale + ' server php');
  assertHighlighted(side.csharp, 'csharp', locale + ' server csharp');
  assertHighlighted(side.jsp, 'jsp', locale + ' server jsp');
  assertHighlighted(side.asp, 'vbscript', locale + ' server asp');
}
// VBScript lexical order: comments and strings share one pass, so a
// string owns an apostrophe inside it and a comment runs to end-of-line
// (a Windows path's backslash must not cut it short).
{
  const probe = `x = "it's fine" ' log at C:\\inetpub\\wwwroot\\path`;
  const tokens = highlighter.tokenize(probe, { lang: 'vbscript' }).tokens;
  const asString = tokens.find((t) => t.value === `"it's fine"`);
  const asComment = tokens.find((t) => t.className === 'comment');
  if (!asString || asString.className !== 'string') {
    throw new Error(
      'site build: probe string token missing: ' + JSON.stringify(tokens),
    );
  }
  if (!asComment || !asComment.value.includes('C:\\inetpub\\wwwroot\\path')) {
    throw new Error(
      'site build: probe comment cut short: ' + JSON.stringify(tokens),
    );
  }
}

for (const locale of ['en', 'ko']) {
  for (const slug of pages) {
    const html = renderPage({ locale, slug, basePath, header });
    const dir = locale === 'en' ? outDir : join(outDir, 'ko');
    mkdirSync(dir, { recursive: true });
    const file = slug === 'index' ? 'index.html' : slug + '/index.html';
    if (slug !== 'index') {
      mkdirSync(join(dir, slug), { recursive: true });
    }
    writeFileSync(join(dir, file), html);
  }
}

console.log('Built ' + pages.length + ' pages x2 locales into ' + outDir);
