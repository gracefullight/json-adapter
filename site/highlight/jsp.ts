import { defineLanguage, type TokenRange } from '@tanstack/highlight/core';

// JSP pages as shown on the site: HTML markup with Java inside
// `<% … %>` scriptlets and `<%= … %>` expressions. The library ships
// java and html but no JSP, so this definition embeds both through
// context.tokenize, colouring the page delimiters as meta. A bare
// Java/labelled excerpt (no delimiters) falls back to java tokenizing,
// and a JSON-shaped config excerpt goes through json when registered —
// the site registers java, html and json alongside this definition.

export const jsp = defineLanguage({
  name: 'jsp',
  aliases: ['jspa'],
  tokenize(code, context) {
    const ranges: TokenRange[] = [];
    let start = 0;
    let sawBlock = false;
    const open = /<%=?/g;
    for (;;) {
      const match = open.exec(code);
      if (!match) {
        break;
      }
      sawBlock = true;
      if (match.index > start && context.hasLanguage('html')) {
        for (const r of context.tokenize(
          code.slice(start, match.index),
          'html',
        )) {
          ranges.push({ ...r, start: r.start + start, end: r.end + start });
        }
      }
      const delimiterEnd = match.index + match[0].length;
      ranges.push({ start: match.index, end: delimiterEnd, className: 'meta' });
      const close = code.indexOf('%>', delimiterEnd);
      const javaEnd = close < 0 ? code.length : close;
      if (context.hasLanguage('java')) {
        for (const r of context.tokenize(
          code.slice(delimiterEnd, javaEnd),
          'java',
        )) {
          ranges.push({
            ...r,
            start: r.start + delimiterEnd,
            end: r.end + delimiterEnd,
          });
        }
      }
      if (close < 0) {
        start = code.length;
        break;
      }
      ranges.push({ start: close, end: close + 2, className: 'meta' });
      start = close + 2;
      open.lastIndex = start;
    }
    if (start < code.length && !sawBlock) {
      // No scriptlets: a JSON-shaped config excerpt (the site's JSP
      // config block) tokenizes as json; otherwise plain markup as html.
      if (context.hasLanguage('json')) {
        ranges.push(...context.tokenize(code, 'json'));
      } else if (context.hasLanguage('html')) {
        ranges.push(...context.tokenize(code, 'html'));
      }
    } else if (start < code.length && context.hasLanguage('html')) {
      for (const r of context.tokenize(code.slice(start), 'html')) {
        ranges.push({ ...r, start: r.start + start, end: r.end + start });
      }
    }
    return ranges;
  },
});
