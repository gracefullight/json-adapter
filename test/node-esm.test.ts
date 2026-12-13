// @vitest-environment node
//
// The client outside a browser: importing the built ESM entry point (as the
// package.json "exports" map resolves it for `import`) must not touch a DOM,
// and every call must run against a stubbed global fetch in plain Node —
// no document, window, location or XMLHttpRequest.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

type Db = typeof import('../dist/json-adapter.mjs');

const ENDPOINT = 'https://api.example.com/adapter/json_adapter.php';

async function freshDb(): Promise<Db> {
  vi.resetModules();
  return import('../dist/json-adapter.mjs');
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

function problemResponse(
  status: number,
  code: string,
  title: string,
): Response {
  return jsonResponse({ type: 'about:blank', title, status, code }, status);
}

function headersOf(options: RequestInit): Record<string, string> {
  return (options.headers || {}) as Record<string, string>;
}

async function tick(): Promise<void> {
  for (let i = 0; i < 5; i++) {
    await Promise.resolve();
  }
}

describe('the built ESM entry point under Node', () => {
  let db: Db;
  let fetchMock: FetchMock;

  beforeEach(async () => {
    db = await freshDb();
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

  it('imports without throwing and exposes the promise API', () => {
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
    for (const name of Object.keys(db) as (keyof Db)[]) {
      expect(typeof db[name], 'export ' + String(name)).toBe('function');
    }
  });

  it('query resolves rows over the absolute URL', async () => {
    const result = db.query<{ id: number }>('getUser', { id: 7 });
    await tick();
    expect(fetchMock.calls).toHaveLength(1);
    expect(fetchMock.calls[0].url.startsWith(ENDPOINT + '?')).toBe(true);
    expect(fetchMock.calls[0].options.method).toBe('GET');
    expect(headersOf(fetchMock.calls[0].options)['X-JA-Version']).toBe('3');
    fetchMock.responses[0].resolve(jsonResponse({ data: [{ id: 7 }] }));
    await expect(result).resolves.toEqual([{ id: 7 }]);
  });

  it('mutate posts JSON and resolves affected/insertId', async () => {
    const result = db.mutate('insertUser', { name: 'Ada' });
    await tick();
    expect(fetchMock.calls[0].url).toBe(ENDPOINT);
    expect(fetchMock.calls[0].options.method).toBe('POST');
    expect(JSON.parse(String(fetchMock.calls[0].options.body))).toEqual({
      name: 'insertUser',
      params: { name: 'Ada' },
    });
    fetchMock.responses[0].resolve(jsonResponse({ affected: 1, insertId: 42 }));
    await expect(result).resolves.toEqual({ affected: 1, insertId: 42 });
  });

  it('batch posts the steps and resolves one result per step', async () => {
    const result = db.batch([
      { name: 'insertOrder', params: { customer: 'Ada' } },
      { name: 'insertLine', params: { orderId: { $insertId: 0 } } },
    ]);
    await tick();
    expect(JSON.parse(String(fetchMock.calls[0].options.body))).toEqual({
      batch: [
        { name: 'insertOrder', params: { customer: 'Ada' } },
        { name: 'insertLine', params: { orderId: { $insertId: 0 } } },
      ],
    });
    fetchMock.responses[0].resolve(
      jsonResponse({
        results: [
          { affected: 1, insertId: 42 },
          { affected: 1, insertId: 7 },
        ],
      }),
    );
    await expect(result).resolves.toEqual([
      { affected: 1, insertId: 42 },
      { affected: 1, insertId: 7 },
    ]);
  });

  it('queryAll posts the reads and resolves per-entry results', async () => {
    const result = db.queryAll([
      { name: 'getUser', params: { id: 7 } },
      { name: 'listUsers', params: {}, page: 1, size: 2 },
    ]);
    await tick();
    expect(JSON.parse(String(fetchMock.calls[0].options.body))).toEqual({
      reads: [
        { name: 'getUser', params: { id: 7 } },
        { name: 'listUsers', params: {}, page: 1, size: 2 },
      ],
    });
    fetchMock.responses[0].resolve(
      jsonResponse({
        results: [
          { status: 200, body: { data: [{ id: 7 }] } },
          {
            status: 200,
            body: { data: [{ id: 1 }], page: { page: 1, size: 2, total: 4 } },
          },
        ],
      }),
    );
    await expect(result).resolves.toEqual([
      { status: 200, body: { data: [{ id: 7 }] } },
      {
        status: 200,
        body: { data: [{ id: 1 }], page: { page: 1, size: 2, total: 4 } },
      },
    ]);
  });

  it('queryKeysetPages walks cursor pages until next is null', async () => {
    const result = db.queryKeysetPages<{ id: number }>('listUsers', undefined, {
      size: 2,
    });
    await tick();
    fetchMock.responses[0].resolve(
      jsonResponse({
        data: [{ id: 1 }, { id: 2 }],
        page: { size: 2, hasMore: true, next: 'cursor-1' },
      }),
    );
    await tick();
    fetchMock.responses[1].resolve(
      jsonResponse({
        data: [{ id: 3 }],
        page: { size: 2, hasMore: false, next: null },
      }),
    );
    await expect(result).resolves.toEqual([
      [{ id: 1 }, { id: 2 }],
      [{ id: 3 }],
    ]);
  });

  it('the typed client runs the same calls', async () => {
    const typed = db.createTypedClient<{
      getUser: {
        kind: 'read';
        params: { id: number };
        filters: never;
        keyset: boolean;
        row: { id: number };
      };
      insertUser: {
        kind: 'write';
        params: { name: string };
        filters: never;
        keyset: boolean;
      };
    }>();
    const rows = typed.query('getUser', { id: 7 });
    await tick();
    fetchMock.responses[0].resolve(jsonResponse({ data: [{ id: 7 }] }));
    await expect(rows).resolves.toEqual([{ id: 7 }]);

    const written = typed.mutate('insertUser', { name: 'Ada' });
    await tick();
    fetchMock.responses[1].resolve(jsonResponse({ affected: 1 }));
    await expect(written).resolves.toMatchObject({ affected: 1 });
  });

  it('a problem response rejects with JsonAdapterError', async () => {
    const result = db.query('nope');
    await tick();
    fetchMock.responses[0].resolve(
      problemResponse(404, 'unknown_query', 'Unknown query'),
    );
    await expect(result).rejects.toBeInstanceOf(db.JsonAdapterError);
    await expect(result).rejects.toMatchObject({
      name: 'JsonAdapterError',
      status: 404,
      code: 'unknown_query',
    });
  });

  it('createIdempotencyKey works (crypto.randomUUID or fallback)', () => {
    const a = db.createIdempotencyKey();
    const b = db.createIdempotencyKey();
    expect(a).not.toBe(b);
    expect(a).toMatch(/^[!-~]+$/);
    expect(a.length).toBeLessThanOrEqual(128);
  });

  it('an already-aborted signal rejects before fetch is called', async () => {
    const controller = new AbortController();
    controller.abort();
    await expect(
      db.query('q', {}, { signal: controller.signal }),
    ).rejects.toMatchObject({ status: 0, code: 'aborted' });
    expect(fetchMock.calls).toHaveLength(0);
  });

  it('aborting mid-flight rejects with aborted', async () => {
    const controller = new AbortController();
    const result = db.query('q', {}, { signal: controller.signal });
    const assertion = expect(result).rejects.toMatchObject({
      status: 0,
      code: 'aborted',
    });
    await tick();
    controller.abort();
    fetchMock.responses[0].reject(new DOMException('Aborted', 'AbortError'));
    await assertion;
  });

  it('the timeout option rejects with timeout', async () => {
    vi.useFakeTimers();
    const result = db.query('q', {}, { timeout: 1000 });
    const assertion = expect(result).rejects.toMatchObject({
      status: 0,
      code: 'timeout',
    });
    await tick();
    await vi.advanceTimersByTimeAsync(1000);
    fetchMock.responses[0].reject(new DOMException('Aborted', 'AbortError'));
    await assertion;
  });

  it('uploads a Blob through fetch without progress', async () => {
    const result = db.upload(new Blob(['hello']), { folder: 'docs' });
    await tick();
    expect(fetchMock.calls).toHaveLength(1);
    expect(fetchMock.calls[0].url).toBe(
      'https://api.example.com/adapter/upload.php',
    );
    const form = fetchMock.calls[0].options.body as FormData;
    expect(form).toBeInstanceOf(FormData);
    expect(form.get('folder')).toBe('docs');
    fetchMock.responses[0].resolve(
      jsonResponse({ file: 'a.txt', folder: 'docs', size: 5 }),
    );
    await expect(result).resolves.toMatchObject({
      file: 'a.txt',
      folder: 'docs',
      size: 5,
    });
  });

  it('upload with onProgress fails with a clear JsonAdapterError, never a ReferenceError', async () => {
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
      name: 'JsonAdapterError',
      status: 0,
      code: 'config_error',
      message: expect.stringContaining('XMLHttpRequest'),
    });
    expect(fetchMock.calls).toHaveLength(0);
  });

  it('a relative endpoint with no page fails telling the caller to configure an absolute URL', async () => {
    const relative = await freshDb();
    relative.configure({ endpoint: '/adapter/json_adapter.php' });
    await expect(relative.query('q')).rejects.toBeInstanceOf(
      relative.JsonAdapterError,
    );
    await expect(relative.query('q')).rejects.toMatchObject({
      name: 'JsonAdapterError',
      status: 0,
      code: 'config_error',
      message: expect.stringContaining('absolute'),
    });
    // upload() throws synchronously for a bad endpoint, exactly as it
    // always has for a missing one (the jsdom suite pins that).
    expect(() =>
      relative.upload(new Blob(['x']), { folder: 'docs' }),
    ).toThrowError(relative.JsonAdapterError);
    expect(() => relative.upload(new Blob(['x']), { folder: 'docs' })).toThrow(
      'absolute',
    );
    expect(fetchMock.calls).toHaveLength(0);
  });

  it('no endpoint at all fails with a configure-an-absolute-URL message', async () => {
    const unconfigured = await freshDb();
    await expect(unconfigured.query('q')).rejects.toMatchObject({
      name: 'JsonAdapterError',
      code: 'config_error',
      message: expect.stringContaining('absolute'),
    });
  });
});
