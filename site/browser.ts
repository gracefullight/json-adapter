import { type ExampleOutput, runSnippet } from './examples/runner';
import { highlightHttpHead, highlightJs, highlightJson } from './highlight';
import type { SimulatedExchange } from './simulated-backend';

function prettyBody(text: string): string {
  try {
    return JSON.stringify(JSON.parse(text), null, 2);
  } catch {
    return text;
  }
}

// The request/response panels are HTTP heads with a JSON body. Split at
// the blank line so the head goes through the http language and the body
// through json; a body that is not JSON stays escaped plain text.
function highlightExchange(text: string): string {
  const split = text.indexOf('\n\n');
  if (split < 0) {
    return highlightHttpHead(text);
  }
  const head = text.slice(0, split);
  const body = text.slice(split + 2);
  try {
    JSON.parse(body);
    return highlightHttpHead(head) + '\n\n' + highlightJson(body);
  } catch {
    return highlightHttpHead(head) + '\n\n' + escapeHtml(body);
  }
}

// The Output panel shows the snippet's return value as JSON text; when
// it is not JSON (a plain string result) it stays escaped plain text.
function highlightOutput(text: string): string {
  try {
    JSON.parse(text);
    return highlightJson(text);
  } catch {
    return escapeHtml(text);
  }
}

function renderExchange(
  exchange: SimulatedExchange,
  text: { request: string; response: string },
): string {
  const req = exchange.request;
  const lines: string[] = [];
  lines.push(req.method + ' ' + req.url);
  for (const key of Object.keys(req.headers)) {
    lines.push(key + ': ' + req.headers[key]);
  }
  if (req.bodyText) {
    lines.push('');
    lines.push(prettyBody(req.bodyText));
  }
  const res = exchange.response;
  const responseLines: string[] = ['HTTP ' + res.status];
  for (const key of Object.keys(res.headers)) {
    responseLines.push(key + ': ' + res.headers[key]);
  }
  responseLines.push('');
  responseLines.push(prettyBody(res.bodyText));
  return (
    '<div class="exchange-part"><h4>' +
    escapeHtml(text.request) +
    '</h4><pre class="th-code">' +
    highlightExchange(lines.join('\n')) +
    '</pre></div>' +
    '<div class="exchange-part"><h4>' +
    escapeHtml(text.response) +
    '</h4><pre class="th-code">' +
    highlightExchange(responseLines.join('\n')) +
    '</pre></div>'
  );
}

function escapeHtml(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}

function labels() {
  const script = document.querySelector('script[data-locale]');
  const locale = script?.getAttribute('data-locale') || 'en';
  return {
    run: locale === 'ko' ? '실행' : 'Run',
    running: locale === 'ko' ? '실행 중…' : 'Running…',
    request: locale === 'ko' ? '요청' : 'Request',
    response: locale === 'ko' ? '응답' : 'Response',
    output: locale === 'ko' ? '출력' : 'Output',
    errorPrefix: locale === 'ko' ? '오류' : 'Error',
  };
}

async function runExample(section: HTMLElement): Promise<void> {
  const textarea = section.querySelector<HTMLTextAreaElement>('textarea.code');
  const exchangeBox = section.querySelector('.exchange');
  const runButton = section.querySelector<HTMLButtonElement>('.run');
  if (!textarea || !exchangeBox || !runButton) {
    return;
  }
  const text = labels();
  runButton.disabled = true;
  const original = runButton.textContent;
  runButton.textContent = text.running;
  try {
    const result: ExampleOutput = await runSnippet(textarea.value);
    let html = '';
    for (const exchange of result.exchanges) {
      html += renderExchange(exchange, text);
    }
    html +=
      '<div class="exchange-part"><h4>' +
      escapeHtml(text.output) +
      '</h4><pre class="th-code">' +
      highlightOutput(result.output) +
      '</pre></div>';
    exchangeBox.innerHTML = html;
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    exchangeBox.innerHTML =
      '<div class="exchange-part"><h4>' +
      escapeHtml(text.errorPrefix) +
      '</h4><pre>' +
      escapeHtml(message) +
      '</pre></div>';
  } finally {
    runButton.disabled = false;
    runButton.textContent = original;
  }
}

function init(): void {
  document.documentElement.classList.add('js');
  const sections = document.querySelectorAll<HTMLElement>('section.example');
  sections.forEach((section) => {
    const textarea =
      section.querySelector<HTMLTextAreaElement>('textarea.code');
    const runButton = section.querySelector<HTMLButtonElement>('.run');
    const resetButton = section.querySelector<HTMLButtonElement>('.reset-code');
    if (!textarea || !runButton) {
      return;
    }
    const initial = textarea.value;
    const preview = section.querySelector<HTMLElement>('.code-preview');
    const renderPreview = () => {
      if (!preview) {
        return;
      }
      // A trailing newline must still show its empty last line; the
      // zero-width space keeps the final line's height in the preview.
      const value = textarea.value;
      const text = value.endsWith('\n') ? value + '​' : value;
      preview.innerHTML = '<code>' + highlightJs(text) + '</code>';
      preview.scrollTop = textarea.scrollTop;
      preview.scrollLeft = textarea.scrollLeft;
    };
    if (preview) {
      const syncScroll = () => {
        preview.scrollTop = textarea.scrollTop;
        preview.scrollLeft = textarea.scrollLeft;
      };
      // The preview is inset:0 in the frame, so it already tracks the
      // textarea's size — including a manual resize — as long as the
      // frame is exactly the textarea's box (both are display:block
      // now). ResizeObserver pins the preview's explicit size to the
      // textarea's anyway, so the two can never drift apart.
      const syncSize = () => {
        preview.style.width = textarea.offsetWidth + 'px';
        preview.style.height = textarea.offsetHeight + 'px';
      };
      textarea.addEventListener('scroll', syncScroll);
      textarea.addEventListener('input', renderPreview);
      if (typeof ResizeObserver !== 'undefined') {
        new ResizeObserver(syncSize).observe(textarea);
      }
      syncSize();
      renderPreview();
    }
    runButton.addEventListener('click', () => {
      void runExample(section);
    });
    resetButton?.addEventListener('click', () => {
      textarea.value = initial;
      renderPreview();
      const exchangeBox = section.querySelector('.exchange');
      if (exchangeBox) {
        exchangeBox.innerHTML = '';
      }
    });
  });
}

if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', init);
} else {
  init();
}
