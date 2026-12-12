import { createHighlighter } from '@tanstack/highlight/core';
import { http } from '@tanstack/highlight/languages/http';
import { js } from '@tanstack/highlight/languages/js';
import { json } from '@tanstack/highlight/languages/json';

// The browser bundle colours three things: the editable example
// previews (js, re-rendered on every input), the Run panels' HTTP
// heads, and their JSON bodies (and the Output panel). Static server
// snippets are highlighted at build time (site/build.mjs) with a wider
// language set; those languages never reach the browser.
export const browserHighlighter = createHighlighter({
  languages: [http, json, js],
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

export function highlightJs(code: string): string {
  return innerHtml(browserHighlighter.highlight(code, { lang: 'js' }).html);
}
