import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

let db;

beforeEach(async () => {
  vi.resetModules();
  db = await import('../src/index.ts');
  globalThis.fetch = vi.fn(() => Promise.reject(new Error('unused')));
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe('log levels', () => {
  it('defaults to silent', () => {
    expect(db.getLogLevel()).toBe('silent');
  });

  it('setLogLevel and getLogLevel control the active level', () => {
    expect(db.getLogLevel()).toBe('silent');
    expect(db.setLogLevel('warn')).toBe('warn');
    expect(db.getLogLevel()).toBe('warn');
  });

  it('ignores invalid levels and keeps the current one', () => {
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {});
    db.setLogLevel('warn');
    const before = db.getLogLevel();
    const result = db.setLogLevel('verbose');
    expect(result).toBe(before);
    expect(db.getLogLevel()).toBe(before);
    expect(
      warn.mock.calls.some((c) =>
        String(c[0]).includes('invalid log level ignored'),
      ),
    ).toBe(true);
  });

  it('stays silent about invalid levels while silent', () => {
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {});
    db.setLogLevel('silent');
    expect(db.setLogLevel('nope')).toBe('silent');
    expect(warn).not.toHaveBeenCalled();
  });
});
