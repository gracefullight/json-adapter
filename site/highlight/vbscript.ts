import { defineLanguage, type TokenRange } from '@tanstack/highlight/core';

// Classic ASP (VBScript) as shown on the site: `<% … %>` script blocks
// in otherwise plain markup, with VBScript code inside. The library
// ships no VBScript language, so this definition covers what the site's
// snippets actually use — comments, strings, numbers, keywords,
// built-in functions/objects and the page delimiters — following the
// shipped languages' shape (owned pattern ranges + context.tokenize
// for the markup around script blocks).

const KEYWORDS = [
  'and',
  'byref',
  'byval',
  'call',
  'case',
  'const',
  'dim',
  'do',
  'each',
  'else',
  'elseif',
  'empty',
  'end',
  'erase',
  'error',
  'exit',
  'false',
  'for',
  'function',
  'goto',
  'if',
  'in',
  'is',
  'let',
  'loop',
  'mod',
  'next',
  'not',
  'nothing',
  'null',
  'on',
  'option',
  'or',
  'private',
  'property',
  'public',
  'redim',
  'rem',
  'resume',
  'select',
  'set',
  'step',
  'sub',
  'then',
  'to',
  'true',
  'withevents',
  'xor',
];

// VBScript built-ins colour as functions; any other call does too.
const BUILTINS = [
  'array',
  'cbool',
  'cbyte',
  'ccur',
  'cdate',
  'cdbl',
  'chr',
  'chrw',
  'cint',
  'clng',
  'csng',
  'cstr',
  'cvar',
  'date',
  'dateadd',
  'datediff',
  'datepart',
  'dateserial',
  'datevalue',
  'day',
  'now',
  'time',
  'timeserial',
  'timevalue',
  'year',
  'month',
  'hour',
  'minute',
  'second',
  'weekday',
  'weekdayname',
  'monthname',
  'hex',
  'oct',
  'int',
  'fix',
  'round',
  'sgn',
  'abs',
  'atn',
  'cos',
  'exp',
  'log',
  'rnd',
  'sin',
  'sqr',
  'tan',
  'asc',
  'ascb',
  'ascw',
  'instr',
  'instrrev',
  'lcase',
  'left',
  'len',
  'ltrim',
  'mid',
  'replace',
  'right',
  'rtrim',
  'space',
  'split',
  'strcomp',
  'string',
  'trim',
  'ucase',
  'join',
  'escape',
  'unescape',
  'formatnumber',
  'formatcurrency',
  'formatdatetime',
  'isarray',
  'isdate',
  'isempty',
  'isnull',
  'isnumeric',
  'isobject',
  'typename',
  'vartype',
  'inputbox',
  'msgbox',
  'createobject',
  'getobject',
  'loadpicture',
  'eof',
  'ubound',
  'lbound',
  'filter',
];

const OBJECTS = [
  'server',
  'request',
  'response',
  'session',
  'application',
  'err',
];

function wordPattern(words: string[]): RegExp {
  return new RegExp(`(?<![\\w$])(?:${words.join('|')})(?![\\w$])`, 'gi');
}

function addRange(
  ranges: TokenRange[],
  occupied: Uint8Array,
  range: TokenRange,
): void {
  if (
    range.start >= range.end ||
    range.start < 0 ||
    range.end > occupied.length
  ) {
    return;
  }
  for (let i = range.start; i < range.end; i++) {
    if (occupied[i]) {
      return;
    }
  }
  ranges.push(range);
  occupied.fill(1, range.start, range.end);
}

function scriptRanges(code: string, base: number): TokenRange[] {
  const ranges: TokenRange[] = [];
  const occupied = new Uint8Array(code.length);
  const run = (
    pattern: RegExp,
    className: TokenRange['className'],
    group = 0,
  ) => {
    pattern.lastIndex = 0;
    for (;;) {
      const match = pattern.exec(code);
      if (!match) {
        break;
      }
      const value = match[group];
      if (!value) {
        if (!match[0]) {
          pattern.lastIndex++;
        }
        continue;
      }
      const start = match.index + (group ? match[0].lastIndexOf(value) : 0);
      addRange(ranges, occupied, {
        start: start + base,
        end: start + value.length + base,
        className,
      });
    }
  };
  // Comments and strings in ONE pass, earliest match wins: a string
  // starting before an apostrophe owns it ("it's" stays one string),
  // and a comment owns everything to end-of-line, backslashes included.
  {
    const lexical =
      /'[^\x0a\x0d]*|\bREM[ \t]+[^\x0a\x0d]*|"(?:""|[^"\x0a\x0d])*(?:"|$)/gi;
    lexical.lastIndex = 0;
    for (;;) {
      const match = lexical.exec(code);
      if (!match) {
        break;
      }
      const value = match[0];
      addRange(ranges, occupied, {
        start: match.index + base,
        end: match.index + value.length + base,
        className: value.startsWith('"') ? 'string' : 'comment',
      });
    }
  }
  run(
    /(?<![\w.])(?:&[Hh][0-9A-Fa-f]+|&[Oo][0-7]+|\d+(?:\.\d*)?(?:[eE][+-]?\d+)?|\.\d+(?:[eE][+-]?\d+)?)(?![\w.])/g,
    'number',
  );
  run(wordPattern(KEYWORDS), 'keyword');
  run(wordPattern(BUILTINS), 'function');
  run(wordPattern(OBJECTS), 'variable');
  run(/(?<=\.)[A-Za-z_]\w*(?=\s*\()/g, 'function');
  run(/\b[A-Za-z_]\w*(?=\s*\()/g, 'function');
  run(/<=|>=|<>|[=<>+\-*/\\^&%]/g, 'operator');
  return ranges;
}

export const vbscript = defineLanguage({
  name: 'vbscript',
  aliases: ['asp', 'classic-asp', 'vb'],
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
      const scriptEnd = close < 0 ? code.length : close;
      ranges.push(
        ...scriptRanges(code.slice(delimiterEnd, scriptEnd), delimiterEnd),
      );
      if (close < 0) {
        start = code.length;
        break;
      }
      ranges.push({ start: close, end: close + 2, className: 'meta' });
      start = close + 2;
      open.lastIndex = start;
    }
    if (start < code.length && !sawBlock) {
      // A bare VBScript excerpt with no delimiters (the site's config
      // snippet): tokenize the whole block as script.
      ranges.push(...scriptRanges(code, 0));
    } else if (start < code.length && context.hasLanguage('html')) {
      for (const r of context.tokenize(code.slice(start), 'html')) {
        ranges.push({ ...r, start: r.start + start, end: r.end + start });
      }
    }
    return ranges;
  },
});
