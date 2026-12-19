import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));

// Read lazily: build.mjs generates content.json before rendering, but
// this module is imported (statically) before that step runs.
let cachedContent = null;
function loadContent() {
  if (!cachedContent) {
    cachedContent = JSON.parse(
      readFileSync(join(here, 'content.json'), 'utf8'),
    );
  }
  return cachedContent;
}

const NAV_ORDER = [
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

const PAGE_EXAMPLES = {
  index: [],
  setup: [],
  read: ['read-get', 'read-body'],
  filters: ['filters'],
  paging: ['paging', 'paging-total-false', 'keyset', 'keyset-walk'],
  write: ['write'],
  batch: ['batch', 'batch-rollback', 'batch-read'],
  idempotency: ['idempotency'],
  uploads: ['uploads'],
  errors: ['errors', 'request-ids'],
  server: [],
};

function esc(value) {
  return String(value)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

// Static snippets arrive already highlighted from build.mjs (TanStack
// Highlight, one <pre class="th-code"> tree per block). The editable
// examples also carry a highlighted preview of the code, layered over
// the textarea and re-rendered on input in the browser; the textarea
// stays the source of truth for Run. There is no plain fallback: every
// block must carry a registered language (build.mjs asserts this).
let highlighter = null;

export function setHighlighter(instance) {
  highlighter = instance;
}

// Versioned asset URLs (?v=<content hash>): the site is served with a
// multi-hour cache on /assets/* (Cloudflare), so an unversioned URL can
// pair new HTML with hours-old CSS/JS after a deploy. build.mjs computes
// the hash of each asset file it writes and registers it here; renderPage
// appends it as a query string (same file names, so nothing else has to
// change). A referenced asset with no registered hash fails the build.
let assetVersions = {};
export function setAssetVersions(versions) {
  assetVersions = versions;
}
function assetUrl(basePath, name) {
  const version = assetVersions[name];
  if (!version) {
    throw new Error(
      'render.mjs: asset "' +
        name +
        '" has no version — register it in build.mjs',
    );
  }
  return esc(basePath) + 'assets/' + name + '?v=' + version;
}

function highlightedBlock(code, lang) {
  if (!highlighter) {
    throw new Error(
      'render.mjs: no highlighter registered (build.mjs sets one)',
    );
  }
  if (!lang) {
    throw new Error('render.mjs: code block without a language');
  }
  return highlighter.highlight(code, { lang }).html;
}

function highlightedInner(code, lang) {
  const html = highlightedBlock(code, lang);
  const start = html.indexOf('<code>') + '<code>'.length;
  const end = html.lastIndexOf('</code>');
  if (start >= end) {
    throw new Error('render.mjs: highlighted output has no <code> body');
  }
  return html.slice(start, end);
}

function pageUrl(basePath, locale, slug) {
  const prefix = locale === 'ko' ? basePath + 'ko/' : basePath;
  return slug === 'index' ? prefix : prefix + slug + '/';
}

function alternates(basePath, slug) {
  return (
    '<link rel="alternate" hreflang="en" href="' +
    esc(pageUrl(basePath, 'en', slug)) +
    '" />\n' +
    '<link rel="alternate" hreflang="ko" href="' +
    esc(pageUrl(basePath, 'ko', slug)) +
    '" />\n'
  );
}

function nav(localeContent, locale, slug, basePath) {
  const items = NAV_ORDER.map((name) => {
    const text = localeContent.pages[name];
    const current = name === slug ? ' aria-current="page"' : '';
    return (
      '<li><a href="' +
      esc(pageUrl(basePath, locale, name)) +
      '"' +
      current +
      '>' +
      esc(text.title) +
      '</a></li>'
    );
  });
  return '<nav aria-label="Pages"><ul>\n' + items.join('\n') + '\n</ul></nav>';
}

function exampleBlock(localeContent, key) {
  const code = localeContent.examples[key] || '';
  return (
    '<section class="example" data-example="' +
    esc(key) +
    '">\n' +
    '<label class="code-label" for="code-' +
    esc(key) +
    '">' +
    esc(key) +
    '</label>\n' +
    '<div class="code-frame">' +
    '<pre class="code-preview th-code" aria-hidden="true"><code>' +
    highlightedInner(code, 'js') +
    '</code></pre>\n' +
    '<textarea id="code-' +
    esc(key) +
    '" class="code" rows="9" wrap="off" spellcheck="false">' +
    esc(code) +
    '</textarea>\n' +
    '</div>\n' +
    '<div class="example-actions">\n' +
    '<button type="button" class="run">' +
    esc(localeContent.run) +
    '</button>\n' +
    '<button type="button" class="reset-code">' +
    esc(localeContent.reset) +
    '</button>\n' +
    '</div>\n' +
    '<div class="exchange" aria-live="polite"></div>\n' +
    '</section>'
  );
}

function serverSideBlocks(localeContent) {
  const side = localeContent.serverSide;
  // php and csharp are shipped languages. jsp and vbscript are the
  // site's own definitions (site/highlight/), registered in build.mjs:
  // the JSP config snippet is JSON-shaped and tokenizes through the
  // embedded json language; the Classic ASP snippet is VBScript.
  const block = (title, code, lang) =>
    '<h3>' + esc(title) + '</h3>\n' + highlightedBlock(code, lang);
  return (
    block('PHP — src/adapters/php', side.php, 'php') +
    '\n' +
    block('.NET — src/adapters/cs', side.csharp, 'csharp') +
    '\n' +
    block('JSP — src/adapters/jsp', side.jsp, 'jsp') +
    '\n' +
    block('Classic ASP — src/adapters/asp', side.asp, 'vbscript') +
    '\n<p>' +
    esc(side.footer) +
    '</p>'
  );
}

export function renderPage({ locale, slug, basePath, header }) {
  const localeContent = loadContent()[locale];
  const page = localeContent.pages[slug];
  const langAttr = locale === 'ko' ? 'ko' : 'en';
  const paragraphs = page.paragraphs
    .map((text) => '<p>' + esc(text) + '</p>')
    .join('\n');
  const examples = (PAGE_EXAMPLES[slug] || [])
    .map((key) => exampleBlock(localeContent, key))
    .join('\n');
  const server = slug === 'server' ? serverSideBlocks(localeContent) : '';
  const repoBase = 'https://github.com/gracefullight/json-adapter';
  return (
    '<!doctype html>\n' +
    '<html lang="' +
    langAttr +
    '">\n<head>\n' +
    '<meta charset="utf-8" />\n' +
    '<meta name="viewport" content="width=device-width, initial-scale=1" />\n' +
    '<title>' +
    esc(page.title) +
    ' — JsonAdapter</title>\n' +
    alternates(basePath, slug) +
    '<link rel="stylesheet" href="' +
    assetUrl(basePath, 'site.css') +
    '" />\n' +
    '<link rel="stylesheet" href="' +
    assetUrl(basePath, 'highlight.css') +
    '" />\n' +
    '</head>\n<body data-locale="' +
    locale +
    '" data-base-path="' +
    esc(basePath) +
    '">\n' +
    '<header>\n' +
    header +
    '\n<p class="simulated-note" role="note">' +
    esc(localeContent.simulatedNote) +
    ' <a href="' +
    repoBase +
    '/blob/main/docs/backend-contract.md">docs/backend-contract.md</a>' +
    ' · <a href="' +
    repoBase +
    '/tree/main/src/adapters">src/adapters</a>' +
    ' · <a href="' +
    repoBase +
    '/tree/main/examples/quickstart-php">examples/quickstart-php</a></p>\n' +
    '</header>\n' +
    nav(localeContent, locale, slug, basePath) +
    '\n<main>\n' +
    '<h1>' +
    esc(page.title) +
    '</h1>\n' +
    '<p class="intro">' +
    esc(page.intro) +
    '</p>\n' +
    paragraphs +
    (examples ? '\n' + examples : '') +
    (server ? '\n' + server : '') +
    '\n<p><a href="' +
    esc(pageUrl(basePath, locale, 'index')) +
    '">' +
    esc(localeContent.backToIndex) +
    '</a></p>\n' +
    '</main>\n' +
    '<footer><p>JsonAdapter — MIT + NO CLAUDE License (MITNC-1.0). <a href="' +
    repoBase +
    '">github.com/gracefullight/json-adapter</a></p></footer>\n' +
    '<script src="' +
    assetUrl(basePath, 'site.js') +
    '" data-locale="' +
    locale +
    '"></script>\n' +
    '</body>\n</html>\n'
  );
}
