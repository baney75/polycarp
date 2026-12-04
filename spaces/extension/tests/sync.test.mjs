// Native messaging sync and fallback in src/background.js: one {op:"sync"} round-trip, partial errors,
// older-host/oversize fallback, transient error preservation, and disconnected clearing.
// Run: node --test tests/sync.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const src = fs.readFileSync(new URL('../src/background.js', import.meta.url), 'utf8');
const start = src.indexOf('const FILTERS_HOST =');
const end = src.indexOf('chrome.alarms.get(FILTERS_ALARM)');
assert.ok(start > 0 && end > start, 'background.js sync block must exist');
const syncBlock = src.slice(start, end) + '\nglobalThis.__sync = { refreshAppFilters, storeAppList, clearAppList };';

function harness({ connected = true, onNative = () => ({ ok: true, filters: [], edits: [] }) } = {}) {
  const local = {};
  const session = {};
  const sent = [];
  const themeCalls = [];
  let askThemeCalls = 0;
  const ctx = {
    JSON, Date, Promise, Array, String, Object, RegExp, Math,
    chrome: {
      runtime: {
        lastError: null,
        sendNativeMessage(host, req, cb) {
          sent.push({ host, req });
          const res = onNative(req);
          if (res && res.__lastError) {
            ctx.chrome.runtime.lastError = { message: res.__lastError };
            cb(undefined);
            ctx.chrome.runtime.lastError = null;
          } else {
            cb(res);
          }
        },
      },
      permissions: { contains: async () => connected },
      storage: {
        local: {
          get: async (k) => ({ [k]: local[k] }),
          set: async (o) => { Object.assign(local, structuredClone(o)); },
        },
        session: {
          get: async (k) => ({ [k]: session[k] }),
          set: async (o) => { Object.assign(session, structuredClone(o)); },
        },
      },
    },
    P: {
      keepTheme: async (r) => { themeCalls.push(r); },
      askTheme: async () => { askThemeCalls += 1; },
    },
    PolycarpFilters: { APP_KEY: 'appFilters' },
    PolycarpEdits: { APP_KEY: 'appEdits', MAX: { edits: 200 } },
  };
  ctx.globalThis = ctx;
  vm.runInNewContext(syncBlock, ctx);
  return {
    refresh: () => ctx.__sync.refreshAppFilters(),
    local, session, sent, themeCalls,
    askThemeCount: () => askThemeCalls,
    setConnected: (v) => { connected = v; },
  };
}

test('sync updates theme, filters, and edits in one native-messaging call', async () => {
  const h = harness({
    onNative: () => ({
      ok: true,
      theme: { mode: 'dark', shared: {}, light: {}, dark: {} },
      stamp: 'abc',
      filters: [{ id: 'f1' }],
      edits: [{ id: 'e1' }],
    }),
  });
  await h.refresh();
  assert.deepEqual(h.sent.map((x) => x.req.op), ['sync']);
  assert.equal(h.themeCalls.length, 1);
  assert.equal(h.themeCalls[0].stamp, 'abc');
  assert.deepEqual(h.local.appFilters, { rules: [{ id: 'f1' }], connected: true });
  assert.deepEqual(h.local.appEdits, { edits: [{ id: 'e1' }], connected: true });
});

test('partial filtersError preserves valid edits and theme', async () => {
  const h = harness({
    onNative: () => ({
      ok: true,
      theme: { mode: 'light', shared: {}, light: {}, dark: {} },
      filtersError: 'filters.json is invalid: bad',
      edits: [{ id: 'e1' }],
    }),
  });
  await h.refresh();
  assert.equal(h.themeCalls.length, 1);
  assert.equal(h.local.appFilters.error, 'filters.json is invalid: bad');
  assert.deepEqual(h.local.appEdits, { edits: [{ id: 'e1' }], connected: true });
});

test('older host without sync or oversize sync falls back to individual ops', async () => {
  for (const err of ['there is no request called sync', 'sync reply too large']) {
    const h = harness({
      onNative: (req) => {
        if (req.op === 'sync') return { ok: false, error: err };
        if (req.op === 'filters') return { ok: true, filters: [{ id: 'f2' }] };
        if (req.op === 'edits') return { ok: true, edits: [{ id: 'e2' }] };
        return { ok: false };
      },
    });
    await h.refresh();
    assert.deepEqual(h.sent.map((x) => x.req.op), ['sync', 'filters', 'edits'], err);
    assert.equal(h.askThemeCount(), 1, err);
    assert.deepEqual(h.local.appFilters.rules, [{ id: 'f2' }], err);
    assert.deepEqual(h.local.appEdits.edits, [{ id: 'e2' }], err);
  }
});

test('transient host exit preserves cached theme while not-found clears it', async () => {
  const transient = harness({ onNative: () => ({ __lastError: 'Native host has exited.' }) });
  await transient.refresh();
  assert.equal(transient.themeCalls.length, 0, 'transient exit must not wipe theme');
  assert.equal(transient.local.appFilters.connected, true);

  const missing = harness({ onNative: () => ({ __lastError: 'Specified native messaging host not found.' }) });
  await missing.refresh();
  assert.deepEqual(missing.themeCalls, [null], 'missing host clears theme');
  assert.deepEqual(missing.local.appFilters, { rules: [], connected: false });
  assert.deepEqual(missing.local.appEdits, { edits: [], connected: false });
});

test('disconnected permission clears theme, filters, and edits without calling native host', async () => {
  const h = harness({ connected: false });
  await h.refresh();
  assert.equal(h.sent.length, 0);
  assert.deepEqual(h.themeCalls, [null]);
  assert.deepEqual(h.local.appFilters, { rules: [], connected: false });
  assert.deepEqual(h.local.appEdits, { edits: [], connected: false });
});
