import { describe, expect, it } from 'vitest';
import * as db from '../src/index.ts';

describe('public exports', () => {
  it('exposes exactly the promise API', () => {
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
    expect(typeof db.queryAll).toBe('function');
    expect(typeof db.queryKeysetPages).toBe('function');
    expect(typeof db.mutate).toBe('function');
    expect(typeof db.batch).toBe('function');
    expect(typeof db.upload).toBe('function');
    expect(typeof db.where).toBe('function');
    expect(typeof db.createIdempotencyKey).toBe('function');
    expect(typeof db.createTypedClient).toBe('function');
    expect(typeof db.JsonAdapterError).toBe('function');
    expect(typeof db.getLogLevel).toBe('function');
    expect(typeof db.setLogLevel).toBe('function');
  });
});
