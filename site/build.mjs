import { createHash } from 'node:crypto';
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
import { renderPage, setAssetVersions, setHighlighter } from './render.mjs';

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

// Versioned asset URLs: /assets/* is cached for hours at the edge, so
// pages reference each asset as assets/<name>?v=<short content hash>.
// The hash is the first 12 hex chars of the file's SHA-256 — long enough
// that a collision cannot resurrect stale CSS/JS. render.mjs fails the
// build if a page references an asset with no registered version, and
// the guard at the end of this build fails if a rendered page ever
// references an asset without its ?v=.
const ASSET_NAMES = ['site.css', 'highlight.css', 'site.js', 'json-adapter.js'];
const assetVersions = {};
for (const name of ASSET_NAMES) {
  const file = join(outDir, 'assets', name);
  if (!existsSync(file)) {
    throw new Error('site build: missing asset assets/' + name);
  }
  assetVersions[name] = createHash('sha256')
    .update(readFileSync(file))
    .digest('hex')
    .slice(0, 12);
}
setAssetVersions(assetVersions);

// Overlay guard: the editable examples layer a highlighted preview
// under a transparent textarea, and the two boxes must be identical or
// the caret and selection sit off the coloured text. highlight.css
// loads after site.css and the library's pre.th-code base rule sets
// padding/background/color/overflow on the preview, so the shared
// .code-frame textarea.code / pre.code-preview rule in site.css must
// exist with the box properties, must out-specify every .th-code rule
// that could match the preview for padding/font-size/line-height/
// border, and must win on load order against any equally specific one.
// This is a simple textual guard over the final CSS text; it protects
// the alignment the owner's bot measured on the live site.
function cssSpecificity(selector) {
  const ids = (selector.match(/#[\w-]+/g) || []).length;
  const classes = (selector.match(/\.[\w-]+/g) || []).length;
  const pseudos = (selector.match(/:[\w-]+/g) || []).length;
  const rest = selector.replace(/[#.][\w-]+/g, ' ').replace(/:[\w-]+/g, ' ');
  const elements = (rest.match(/[a-zA-Z][\w-]*/g) || []).length;
  return [ids, classes + pseudos, elements];
}
function compareSpecificity(a, b) {
  for (let i = 0; i < 3; i++) {
    if (a[i] !== b[i]) {
      return a[i] - b[i];
    }
  }
  return 0;
}
function parseCssRules(cssText) {
  const rules = [];
  const rulePattern = /([^{}]+)\{([^{}]*)\}/g;
  for (const match of cssText.matchAll(rulePattern)) {
    rules.push({
      selectors: match[1]
        .split(',')
        .map((s) => s.trim())
        .filter(Boolean),
      body: match[2],
      index: match.index,
    });
  }
  return rules;
}
function declarationsOf(body) {
  const declarations = {};
  for (const part of body.split(';')) {
    const colon = part.indexOf(':');
    if (colon < 0) {
      continue;
    }
    declarations[part.slice(0, colon).trim()] = part
      .slice(colon + 1)
      .trim()
      .toLowerCase();
  }
  return declarations;
}
{
  const siteCss = readFileSync(join(outDir, 'assets', 'site.css'), 'utf8');
  const highlightCss = readFileSync(
    join(outDir, 'assets', 'highlight.css'),
    'utf8',
  );
  const documents = [
    { name: 'site.css', text: siteCss },
    { name: 'highlight.css', text: highlightCss },
  ];
  const rules = documents.flatMap((doc) =>
    parseCssRules(doc.text).map((rule) => ({ ...rule, file: doc.name })),
  );
  const sharedSelector = '.code-frame pre.code-preview';
  const shared = rules.find((rule) => rule.selectors.includes(sharedSelector));
  if (!shared) {
    throw new Error(
      'site build: shared editor rule for "' +
        sharedSelector +
        '" is missing from site.css — the textarea and its preview must share one box rule',
    );
  }
  const sharedDecls = declarationsOf(shared.body);
  for (const property of [
    'font-family',
    'font-size',
    'line-height',
    'padding',
    'margin',
    'tab-size',
    'white-space',
    'box-sizing',
  ]) {
    if (!(property in sharedDecls)) {
      throw new Error(
        'site build: shared editor rule does not set ' +
          property +
          ' — the textarea and its highlighted preview can drift apart',
      );
    }
  }
  if (!/\bborder(?:-(?:top|right|bottom|left|width))?\s*:/.test(shared.body)) {
    throw new Error(
      'site build: shared editor rule does not set a border width',
    );
  }
  const sharedSpec = cssSpecificity(sharedSelector);
  const guarded = ['padding', 'font-size', 'line-height', 'border'];
  for (const rule of rules) {
    if (rule === shared) {
      continue;
    }
    // A rule threatens the preview only if one of its selectors can
    // match the <pre class="code-preview th-code"> element: it targets
    // a pre (or no element) and mentions .th-code or .code-preview.
    const threatening = rule.selectors.filter((selector) => {
      // The threat is the library's .th-code base rule in the
      // later-loaded highlight.css; the site's own preview rule
      // legitimately restates the border colour on top of the shared
      // transparent width.
      if (!selector.includes('.th-code')) {
        return false;
      }
      // Only a rule whose subject is the <pre> itself can set its box:
      // .code-frame pre.code-preview code styles the inner <code>, and
      // .th-code--line-numbers code styles that code too.
      const subject = selector
        .trim()
        .split(/[\s>+~]+/)
        .pop();
      return /(?:^|\s)pre(?:\.|$|#|:)/.test(subject) || subject.startsWith('.');
    });
    if (threatening.length === 0) {
      continue;
    }
    const decls = declarationsOf(rule.body);
    const conflicts = guarded.filter(
      (property) =>
        property in decls ||
        (property === 'border' &&
          [
            'border-top',
            'border-right',
            'border-bottom',
            'border-left',
            'border-width',
          ].some((side) => side in decls)),
    );
    if (conflicts.length === 0) {
      continue;
    }
    for (const selector of threatening) {
      const spec = cssSpecificity(selector);
      const cmp = compareSpecificity(spec, sharedSpec);
      if (cmp > 0 || (cmp === 0 && rule.index >= shared.index)) {
        throw new Error(
          'site build: ' +
            rule.file +
            ' rule "' +
            selector +
            '" sets ' +
            conflicts.join(', ') +
            ' and would override the shared editor rule ' +
            '(specificity ' +
            spec.join('-') +
            ' vs ' +
            sharedSpec.join('-') +
            ') — keep .code-frame pre.code-preview ahead of the library base styles',
        );
      }
    }
  }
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
    // Fail the build if a page references an asset without its ?v=
    // version: an unversioned URL can be served stale for hours (the
    // /assets/* cache lifetime), pairing new HTML with old CSS/JS.
    for (const name of ASSET_NAMES) {
      const plain = 'assets/' + name + '"';
      if (html.includes(plain)) {
        throw new Error(
          'site build: ' +
            file +
            ' references assets/' +
            name +
            ' without a ?v= version',
        );
      }
    }
  }
}

// Fail the build if any page references an asset that was not versioned.
for (const locale of ['en', 'ko']) {
  for (const slug of pages) {
    const dir = locale === 'en' ? outDir : join(outDir, 'ko');
    const file = slug === 'index' ? 'index.html' : slug + '/index.html';
    const html = readFileSync(join(dir, file), 'utf8');
    for (const ref of html.matchAll(/assets\/[\w.-]+(?:\?v=([\w-]+))?/g)) {
      if (ref[1]) {
        continue;
      }
      throw new Error(
        'site build: ' +
          file +
          ' references "' +
          ref[0] +
          '" without a ?v= version',
      );
    }
  }
}

console.log('Built ' + pages.length + ' pages x2 locales into ' + outDir);
