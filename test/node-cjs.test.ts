// @vitest-environment node
//
// The CommonJS twin of node-esm.test.ts: the same checks against the built
// CJS entry point the package.json "exports" map resolves for `require`, so
// both published entry points are proven to load and run without a DOM.
import { createRequire } from 'node:module';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const require_ = createRequire(import.meta.url);

type Db = typeof import('../dist/json-adapter.mjs');

const ENDPOINT = 'https://api.example.com/adapter/json_adapter.php';

function freshDb(): Db {
  const path = require_.resolve('../dist/json-adapter.cjs');
  delete require_.cache[path];
  return require_('../dist/json-adapter.cjs') as Db;
}

interface FetchCall {
  url: string;
  options: RequestInit;
}

interface FetchMock {
  calls: FetchCall[];
  responses: {
    resolve: (value: Response) => void;
    reject: (reason: unknown) => void;
  }[];
}

const originalFetch = globalThis.fetch;

function spyFetch(): FetchMock {
  const calls: FetchCall[] = [];
  const responses: FetchMock['responses'] = [];
  globalThis.fetch = vi.fn((url: RequestInfo | URL, options?: RequestInit) => {
    calls.push({ url: String(url), options: options || {} });
    return new Promise<Response>((resolve, reject) => {
      responses.push({ resolve, reject });
    });
  }) as unknown as typeof fetch;
  return { calls, responses };
}

function jsonResponse(body: unknown, status = 200): Response {
  return {
    ok: status >= 200 && status < 300,
    status,
    statusText: status === 200 ? 'OK' : 'HTTP ' + status,
    headers: { get: () => null },
    json: () => Promise.resolve(body),
  } as unknown as Response;
}

function headersOf(options: RequestInit): Record<string, string> {
  return (options.headers || {}) as Record<string, string>;
}

async function tick(): Promise<void> {
  for (let i = 0; i < 5; i++) {
    await Promise.resolve();
  }
}

describe('the built CJS entry point under Node', () => {
  let db: Db;
  let fetchMock: FetchMock;

  beforeEach(() => {
    db = freshDb();
    fetchMock = spyFetch();
    db.configure({ endpoint: ENDPOINT });
  });

  afterEach(() => {
    globalThis.fetch = originalFetch;
    vi.useRealTimers();
  });

  it('runs without DOM globals', () => {
    expect(typeof document).toBe('undefined');
    expect(typeof window).toBe('undefined');
    expect(typeof location).toBe('undefined');
    expect(typeof XMLHttpRequest).toBe('undefined');
  });

  it('loads via require and exposes the promise API', () => {
    expect(Object.keys(db).sort()).toEqual([
      'JsonAdapterError',
      'batch',
      'configure',
      'createIdempotencyKey',
      'createTypedClient',
      'getLogLevel',
      'mutate',
      'query',
      'queryAll',
      'queryKeysetPages',
      'setLogLevel',
      'upload',
      'where',
    ]);
    expect(typeof db.configure).toBe('function');
    expect(typeof db.query).toBe('function');
    expect(typeof db.JsonAdapterError).toBe('function');
  });

  it('query resolves rows over the absolute URL', async () => {
    const result = db.query<{ id: number }>('getUser', { id: 7 });
    await tick();
    expect(fetchMock.calls[0].url.startsWith(ENDPOINT + '?')).toBe(true);
    expect(headersOf(fetchMock.calls[0].options)['X-JA-Version']).toBe('3');
    fetchMock.responses[0].resolve(jsonResponse({ data: [{ id: 7 }] }));
    await expect(result).resolves.toEqual([{ id: 7 }]);
  });

  it('mutate, batch, queryAll and queryKeysetPages work', async () => {
    const mutated = db.mutate('insertUser', { name: 'Ada' });
    await tick();
    fetchMock.responses[0].resolve(jsonResponse({ affected: 1, insertId: 42 }));
    await expect(mutated).resolves.toEqual({ affected: 1, insertId: 42 });

    const batched = db.batch([{ name: 'insertUser', params: { name: 'Ada' } }]);
    await tick();
    fetchMock.responses[1].resolve(
      jsonResponse({ results: [{ affected: 1 }] }),
    );
    await expect(batched).resolves.toEqual([{ affected: 1 }]);

    const all = db.queryAll([{ name: 'getUser', params: { id: 7 } }]);
    await tick();
    fetchMock.responses[2].resolve(
      jsonResponse({
        results: [{ status: 200, body: { data: [{ id: 7 }] } }],
      }),
    );
    await expect(all).resolves.toEqual([
      { status: 200, body: { data: [{ id: 7 }] } },
    ]);

    const pages = db.queryKeysetPages<{ id: number }>('listUsers', undefined, {
      size: 2,
    });
    await tick();
    fetchMock.responses[3].resolve(
      jsonResponse({
        data: [{ id: 1 }],
        page: { size: 2, hasMore: false, next: null },
      }),
    );
    await expect(pages).resolves.toEqual([[{ id: 1 }]]);
  });

  it('the typed client and JsonAdapterError work', async () => {
    const typed = db.createTypedClient<{
      getUser: {
        kind: 'read';
        params: { id: number };
        filters: never;
        keyset: boolean;
        row: { id: number };
      };
    }>();
    const rows = typed.query('getUser', { id: 7 });
    await tick();
    fetchMock.responses[0].resolve(jsonResponse({ data: [{ id: 7 }] }));
    await expect(rows).resolves.toEqual([{ id: 7 }]);

    const failed = db.query('nope');
    await tick();
    fetchMock.responses[1].resolve(
      jsonResponse(
        {
          type: 'about:blank',
          title: 'Unknown query',
          status: 404,
          code: 'unknown_query',
        },
        404,
      ),
    );
    await expect(failed).rejects.toBeInstanceOf(db.JsonAdapterError);
  });

  it('an AbortSignal and the timeout option work', async () => {
    const controller = new AbortController();
    controller.abort();
    await expect(
      db.query('q', {}, { signal: controller.signal }),
    ).rejects.toMatchObject({ status: 0, code: 'aborted' });
    expect(fetchMock.calls).toHaveLength(0);

    vi.useFakeTimers();
    try {
      const slow = db.query('q', {}, { timeout: 250 });
      const assertion = expect(slow).rejects.toMatchObject({
        status: 0,
        code: 'timeout',
      });
      await vi.advanceTimersByTimeAsync(250);
      fetchMock.responses[0].reject(new DOMException('Aborted', 'AbortError'));
      await assertion;
    } finally {
      vi.useRealTimers();
    }
  });

  it('upload without progress works; with onProgress it fails clearly', async () => {
    const stored = db.upload(new Blob(['hello']), { folder: 'docs' });
    await tick();
    fetchMock.responses[0].resolve(
      jsonResponse({ file: 'a.txt', folder: 'docs', size: 5 }),
    );
    await expect(stored).resolves.toMatchObject({ file: 'a.txt' });

    await expect(
      db.upload(new Blob(['x']), {
        folder: 'docs',
        onProgress: () => {},
      }),
    ).rejects.toBeInstanceOf(db.JsonAdapterError);
    await expect(
      db.upload(new Blob(['x']), {
        folder: 'docs',
        onProgress: () => {},
      }),
    ).rejects.toMatchObject({
      code: 'config_error',
      message: expect.stringContaining('XMLHttpRequest'),
    });
  });

  it('a relative endpoint fails telling the caller to configure an absolute URL', async () => {
    const relative = freshDb();
    relative.configure({
      endpoint: '/adapter/json_adapter.php',
      fetch: globalThis.fetch,
    });
    await expect(relative.query('q')).rejects.toBeInstanceOf(
      relative.JsonAdapterError,
    );
    await expect(relative.query('q')).rejects.toMatchObject({
      code: 'config_error',
      message: expect.stringContaining('absolute'),
    });
  });
});
