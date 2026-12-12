import { createHighlighter } from '@tanstack/highlight/core';
import { http } from '@tanstack/highlight/languages/http';
import { json } from '@tanstack/highlight/languages/json';

// The browser bundle only ever colours the Run panels: the request and
// response heads are HTTP, their bodies (and the Output panel) are JSON.
// Static snippets are highlighted at build time (site/build.mjs) with a
// wider language set; those languages never reach the browser.
export const browserHighlighter = createHighlighter({
  languages: [http, json],
});

function innerHtml(html: string): string {
  // highlight() returns one <pre><code>…</code></pre> tree. The panels
  // already own their <pre> box, so keep only the token markup inside.
  const start = html.indexOf('<code>') + '<code>'.length;
  const end = html.lastIndexOf('</code>');
  return start < end ? html.slice(start, end) : html;
}

export function highlightJson(code: string): string {
  return innerHtml(browserHighlighter.highlight(code, { lang: 'json' }).html);
}

export function highlightHttpHead(code: string): string {
  return innerHtml(browserHighlighter.highlight(code, { lang: 'http' }).html);
}
