#!/usr/bin/env node
/**
 * Differential end-to-end harness for Coronet vs the reference PocketBase.
 *
 * Usage:
 *   node tests/e2e/run.mjs          # reference (8191) vs Coronet (8192)
 *   node tests/e2e/run.mjs --self   # reference (8191) vs reference (8193)
 *   E2E_TENANT_MODE=prefix node tests/e2e/run.mjs        # Coronet serves one tenant under /t/e2e
 *   E2E_TENANT_MODE=subdomain node tests/e2e/run.mjs     # Coronet serves one tenant at e2e.localhost
 *
 * With E2E_TENANT_MODE the Coronet side runs as a multi-tenant host
 * (`coronet tenants serve`) serving the single tenant TENANT_SLUG, and the SDK
 * base URL points at that tenant. The reference side stays a plain PocketBase:
 * the point is that a tenant must look exactly like a standalone server.
 */

import fs from 'node:fs';
import net from 'node:net';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { lookup as dnsLookup } from 'node:dns/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';
import PocketBase, { BaseAuthStore, ClientResponseError } from 'pocketbase';
import { createMailHelper } from './lib/mail.mjs';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const ROOT = path.resolve(__dirname, '../..');

const SELF = process.argv.includes('--self');
const ONLY = (() => {
  const arg = process.argv.find((a) => a.startsWith('--only='));
  return arg ? arg.slice('--only='.length) : null;
})();

const SUPERUSER_EMAIL = 'admin@example.com';
const SUPERUSER_PASSWORD = '1234567890';

const REF_BIN = process.env.E2E_REF_BIN
  ? path.resolve(process.env.E2E_REF_BIN)
  : path.join(ROOT, 'tmp/pocketbase-ref');
const ACCEPTED_DIFFS_PATH = path.join(__dirname, 'accepted-diffs.json');
// E2E_SLOT=<name> isolates concurrent runs (own ports, data dirs, report);
// E2E_NB_BIN overrides the Coronet binary under test.
const SLOT = process.env.E2E_SLOT || '';
const SLOT_SUFFIX = SLOT ? '_' + SLOT : '';
const PORT_BASE = Number(process.env.E2E_PORT_BASE || 8191);
const NB_BIN = process.env.E2E_NB_BIN ? path.resolve(process.env.E2E_NB_BIN) : path.join(ROOT, 'tmp/coronet-dev');
// E2E_TENANT_MODE runs the Coronet side as a multi-tenant host serving one
// tenant (TENANT_SLUG) instead of `coronet serve`:
//   ''           today's behaviour exactly (single-tenant `coronet serve`)
//   'prefix'     `coronet tenants serve --mode=prefix`, SDK base URL
//                http://127.0.0.1:<port>/t/<slug>
//   'subdomain'  `coronet tenants serve --mode=subdomain --domain=<E2E_TENANT_DOMAIN>`,
//                SDK base URL http://<slug>.<domain>:<port>
// The reference side is always a plain PocketBase. The tenant is provisioned
// with `coronet tenants create <slug> --root=<dir> --superuser=... --password=...`
// before serving (the multi-tenant equivalent of `superuser upsert --dir=...`,
// which the single-tenant path uses), and everything hand-built (file URLs,
// realtime, raw fetches) goes through the tenant base URL below.
const TENANT_MODE = (process.env.E2E_TENANT_MODE || '').trim();
const TENANT_SLUG = process.env.E2E_TENANT_SLUG || 'e2e';
const TENANT_DOMAIN = process.env.E2E_TENANT_DOMAIN || 'localhost';
const REF_DIR = path.join(ROOT, 'tmp/e2e_ref' + SLOT_SUFFIX);
const NB_DIR = path.join(ROOT, 'tmp/e2e_nb' + SLOT_SUFFIX);
const REF2_DIR = path.join(ROOT, 'tmp/e2e_ref2' + SLOT_SUFFIX);
// PocketBase resolves its default migrations dir to <dataDir>/../pb_migrations
// and writes auto-migrations there while serving. Give each reference server
// its own freshly-cleared directory to stay isolated from stale test state.
const REF_MIGRATIONS_DIR = path.join(ROOT, 'tmp/e2e_ref_migrations' + SLOT_SUFFIX);
const REF2_MIGRATIONS_DIR = path.join(ROOT, 'tmp/e2e_ref2_migrations' + SLOT_SUFFIX);
const REPORT_PATH = path.join(ROOT, 'tmp/e2e_report' + SLOT_SUFFIX + '.txt');

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// ---------------------------------------------------------------------------
// Minimal EventSource polyfill (Node has fetch/streams but no global EventSource)
// ---------------------------------------------------------------------------
class MiniEventSource {
  constructor(url) {
    this.url = String(url);
    this.readyState = 0;
    this.listeners = new Map();
    this.onopen = null;
    this.onerror = null;
    this.onmessage = null;
    this.lastEventId = '';
    this._closed = false;
    this._abort = new AbortController();
    this._connect();
  }

  addEventListener(type, listener) {
    if (!this.listeners.has(type)) this.listeners.set(type, []);
    this.listeners.get(type).push(listener);
  }

  removeEventListener(type, listener) {
    const list = this.listeners.get(type);
    if (!list) return;
    const idx = list.indexOf(listener);
    if (idx >= 0) list.splice(idx, 1);
  }

  close() {
    this._closed = true;
    this.readyState = 2;
    try {
      this._abort.abort();
    } catch {
      /* ignore */
    }
  }

  async _connect() {
    try {
      const res = await fetch(this.url, {
        headers: { Accept: 'text/event-stream' },
        signal: this._abort.signal,
      });
      if (!res.ok || !res.body) {
        throw new Error(`EventSource HTTP ${res.status}`);
      }
      this.readyState = 1;
      if (this.onopen) this.onopen({ type: 'open' });
      const reader = res.body.getReader();
      const decoder = new TextDecoder();
      let buffer = '';
      while (!this._closed) {
        const { value, done } = await reader.read();
        if (done) break;
        buffer += decoder.decode(value, { stream: true }).replace(/\r\n/g, '\n');
        let idx;
        while ((idx = buffer.indexOf('\n\n')) >= 0) {
          const frame = buffer.slice(0, idx);
          buffer = buffer.slice(idx + 2);
          this._dispatchFrame(frame);
        }
      }
      if (!this._closed) this._fail(new Error('EventSource stream ended'));
    } catch (err) {
      if (!this._closed) this._fail(err);
    }
  }

  _dispatchFrame(frame) {
    let id = this.lastEventId;
    let event = 'message';
    const data = [];
    for (const line of frame.split('\n')) {
      if (!line || line.startsWith(':')) continue;
      const colon = line.indexOf(':');
      const field = colon < 0 ? line : line.slice(0, colon);
      let value = colon < 0 ? '' : line.slice(colon + 1);
      if (value.startsWith(' ')) value = value.slice(1);
      if (field === 'id') id = value;
      else if (field === 'event') event = value;
      else if (field === 'data') data.push(value);
    }
    if (!data.length) return;
    this.lastEventId = id;
    const evt = { type: event, data: data.join('\n'), lastEventId: id, origin: this.url };
    const listeners = [...(this.listeners.get(event) || [])];
    if (event === 'message' && this.onmessage) {
      try {
        this.onmessage(evt);
      } catch (err) {
        console.error(err);
      }
    }
    for (const fn of listeners) {
      try {
        fn(evt);
      } catch (err) {
        console.error(err);
      }
    }
  }

  _fail(err) {
    this.readyState = 2;
    const evt = { type: 'error', error: err };
    if (this.onerror) {
      try {
        this.onerror(evt);
      } catch {
        /* ignore */
      }
    }
    for (const fn of [...(this.listeners.get('error') || [])]) {
      try {
        fn(evt);
      } catch {
        /* ignore */
      }
    }
  }
}
if (typeof globalThis.EventSource === 'undefined') {
  globalThis.EventSource = MiniEventSource;
}

// ---------------------------------------------------------------------------
// Normalization
// ---------------------------------------------------------------------------

function deepSortAndSanitize(value) {
  if (Array.isArray(value)) return value.map(deepSortAndSanitize);
  if (value && typeof value === 'object') {
    const out = {};
    for (const key of Object.keys(value).sort()) {
      out[key] = deepSortAndSanitize(value[key]);
    }
    return out;
  }
  if (typeof value === 'number') {
    if (!Number.isFinite(value)) return null;
    if (Object.is(value, -0)) return 0;
    return value;
  }
  if (typeof value === 'bigint') return value.toString();
  if (typeof value === 'undefined') return null;
  return value;
}

function loadAcceptedDiffs() {
  let parsed;
  try {
    parsed = JSON.parse(fs.readFileSync(ACCEPTED_DIFFS_PATH, 'utf8'));
  } catch (err) {
    throw new Error(`Cannot read accepted-diffs allowlist ${ACCEPTED_DIFFS_PATH}: ${err.message}`);
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw new Error(`${ACCEPTED_DIFFS_PATH} must be a JSON object mapping scenario name -> reason`);
  }
  for (const [name, reason] of Object.entries(parsed)) {
    if (typeof reason !== 'string' || !reason.trim()) {
      throw new Error(`${ACCEPTED_DIFFS_PATH}: reason for "${name}" must be a non-empty string`);
    }
  }
  return parsed;
}

function makeNormalizer() {
  const maps = {
    token: new Map(),
    file: new Map(),
    client: new Map(),
    id: new Map(),
  };
  const counters = { token: 0, date: 0, file: 0, client: 0, id: 0 };

  const placeholder = (kind, raw) => {
    const map = maps[kind];
    if (map.has(raw)) return map.get(raw);
    counters[kind] += 1;
    const tag = `__${kind.toUpperCase()}_${counters[kind]}__`;
    map.set(raw, tag);
    return tag;
  };

  // Dates are numbered per *occurrence* in first-seen order (after key sorting
  // and recursive traversal) instead of being deduplicated by raw value.
  // Wall-clock timestamps are not reproducible between two servers: two writes
  // in one request can fall in the same millisecond on one server and in
  // adjacent milliseconds on the other. Deduplicating equal raw strings then
  // collapses two placeholders into one on one side only and shifts every
  // later __DATE_n__ number (the collections_import flake). Numbering each
  // occurrence compares the date fields' presence/position/shape without
  // depending on millisecond collisions; exact or near-equal timestamp values
  // are inherently timing-dependent and are not compared.
  const datePlaceholder = () => {
    counters.date += 1;
    return `__DATE_${counters.date}__`;
  };

  const patterns = [
    // JWT tokens (auth tokens, file tokens, verification tokens)
    ['token', /eyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/g],
    // PocketBase / ISO dates (UTC, optional milliseconds, optional offset)
    [
      'date',
      /\b\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})?\b/g,
    ],
    // Stored upload filenames: <base>_<10 random alnum><ext>
    ['file', /[A-Za-z0-9][A-Za-z0-9_-]*_[A-Za-z0-9]{10}(?:\.[A-Za-z0-9]{1,20}){1,2}/g],
    // Realtime client ids (40 random alnum chars)
    ['client', /(?<![A-Za-z0-9])[A-Za-z0-9]{40}(?![A-Za-z0-9])/g],
  ];

  const normalizeString = (input) => {
    let s = input;
    for (const [kind, re] of patterns) {
      s = s.replace(re, (match) =>
        kind === 'date' ? datePlaceholder() : placeholder(kind, match),
      );
    }
    // Scaffold auth index random suffix (scaffold collection id is empty)
    s = s.replace(/\b(idx_(?:tokenKey|email)_)([a-z0-9]{10})\b/g, (_m, prefix, suffix) => {
      return prefix + placeholder('id', `scaffold:${suffix}`);
    });
    // View collection cloned field ids: _clone_<4 random chars>
    s = s.replace(/_clone_[A-Za-z0-9]{4}\b/g, (match) => placeholder('id', match));
    // Dry-run view temporary collection names: temp_view_<5 random chars>
    s = s.replace(/\btemp_view_[A-Za-z0-9]{5}\b/g, (match) => placeholder('id', match));
    // Collection ids (pbc_...)
    s = s.replace(/pbc_[A-Za-z0-9]+/g, (match) => placeholder('id', match));
    // UUID-like ids (e.g. some logs/backups)
    s = s.replace(
      /\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/g,
      (match) => placeholder('id', match),
    );
    // Record/log ids (15 lowercase alphanumeric chars)
    s = s.replace(/(?<![A-Za-z0-9_])[a-z0-9]{15}(?![A-Za-z0-9_])/g, (match) =>
      placeholder('id', match),
    );
    return s;
  };

  const walk = (value, key) => {
    if (typeof value === 'string') return normalizeString(value);
    if (Array.isArray(value)) return value.map((item) => walk(item, key));
    if (value && typeof value === 'object') {
      const out = {};
      // `llms` is a Coronet-only settings key (the /llm.txt switch); PocketBase
      // has no counterpart, so it is left out of settings comparisons.
      const isSettings = 'smtp' in value && 'meta' in value && 'batch' in value;
      for (const k of Object.keys(value)) {
        if (isSettings && k === 'llms') continue;
        if (k === 'execTime' && typeof value[k] === 'number') {
          out[k] = 0;
        } else {
          out[k] = walk(value[k], k);
        }
      }
      return out;
    }
    return value;
  };

  return (result) => {
    let sanitized;
    try {
      sanitized = result === undefined ? null : JSON.parse(JSON.stringify(result));
    } catch {
      sanitized = deepSortAndSanitize(result);
    }
    sanitized = deepSortAndSanitize(sanitized);
    return walk(sanitized, '');
  };
}

function normalizeResult(result) {
  return makeNormalizer()(result);
}

function errorToJson(err) {
  if (err instanceof ClientResponseError || err?.name?.startsWith?.('ClientResponseError')) {
    return { status: err.status, response: err.response };
  }
  throw err;
}

// ---------------------------------------------------------------------------
// Unified diff (minimal LCS line diff)
// ---------------------------------------------------------------------------

function diffLines(aText, bText) {
  const a = aText.split('\n');
  const b = bText.split('\n');

  let prefix = 0;
  while (prefix < a.length && prefix < b.length && a[prefix] === b[prefix]) prefix++;
  let suffix = 0;
  while (
    suffix < a.length - prefix &&
    suffix < b.length - prefix &&
    a[a.length - 1 - suffix] === b[b.length - 1 - suffix]
  ) {
    suffix++;
  }

  const aMid = a.slice(prefix, a.length - suffix);
  const bMid = b.slice(prefix, b.length - suffix);
  const ops = []; // { type: '=', '-', '+', ai, bi, text }

  for (let i = 0; i < prefix; i++) ops.push({ type: '=', ai: i, bi: i, text: a[i] });
  ops.push(...lcsOps(aMid, bMid, prefix, prefix));
  for (let i = 0; i < suffix; i++) {
    ops.push({
      type: '=',
      ai: a.length - suffix + i,
      bi: b.length - suffix + i,
      text: a[a.length - suffix + i],
    });
  }

  // Group into hunks with 3 lines of context.
  const context = 3;
  const changed = [];
  ops.forEach((op, idx) => {
    if (op.type !== '=') changed.push(idx);
  });
  if (!changed.length) return '';

  const ranges = [];
  for (const idx of changed) {
    const start = Math.max(0, idx - context);
    const end = Math.min(ops.length, idx + context + 1);
    if (ranges.length && start <= ranges[ranges.length - 1][1]) {
      ranges[ranges.length - 1][1] = Math.max(ranges[ranges.length - 1][1], end);
    } else {
      ranges.push([start, end]);
    }
  }

  const out = ['--- reference', '+++ candidate'];
  for (const [start, end] of ranges) {
    const slice = ops.slice(start, end);
    let aStart = 1;
    let bStart = 1;
    let aCount = 0;
    let bCount = 0;
    let seen = false;
    for (const op of slice) {
      if (!seen && op.type !== '+') {
        aStart = op.ai + 1;
        seen = true;
        break;
      }
    }
    if (!seen) aStart = (slice.find((o) => o.ai !== undefined)?.ai ?? 0) + 1;

    let firstA = slice.find((op) => op.ai !== undefined);
    let firstB = slice.find((op) => op.bi !== undefined);
    aStart = firstA ? firstA.ai + 1 : 0;
    bStart = firstB ? firstB.bi + 1 : 0;
    for (const op of slice) {
      if (op.type === '=') {
        aCount++;
        bCount++;
      } else if (op.type === '-') aCount++;
      else if (op.type === '+') bCount++;
    }
    out.push(`@@ -${aStart},${aCount} +${bStart},${bCount} @@`);
    for (const op of slice) {
      out.push(`${op.type}${op.text}`);
    }
  }
  return out.join('\n');
}

function lcsOps(a, b, aOffset, bOffset) {
  const n = a.length;
  const m = b.length;
  if (!n) return b.map((text, j) => ({ type: '+', bi: bOffset + j, text }));
  if (!m) return a.map((text, i) => ({ type: '-', ai: aOffset + i, text }));

  // Guard against pathological memory usage; fall back to replace-all.
  if (n * m > 8_000_000) {
    return [
      ...a.map((text, i) => ({ type: '-', ai: aOffset + i, text })),
      ...b.map((text, j) => ({ type: '+', bi: bOffset + j, text })),
    ];
  }

  const dp = new Int32Array((n + 1) * (m + 1));
  const width = m + 1;
  for (let i = n - 1; i >= 0; i--) {
    for (let j = m - 1; j >= 0; j--) {
      if (a[i] === b[j]) {
        dp[i * width + j] = dp[(i + 1) * width + j + 1] + 1;
      } else {
        const down = dp[(i + 1) * width + j];
        const right = dp[i * width + j + 1];
        dp[i * width + j] = down >= right ? down : right;
      }
    }
  }
  const ops = [];
  let i = 0;
  let j = 0;
  while (i < n && j < m) {
    if (a[i] === b[j]) {
      ops.push({ type: '=', ai: aOffset + i, bi: bOffset + j, text: a[i] });
      i++;
      j++;
    } else if (dp[(i + 1) * width + j] >= dp[i * width + j + 1]) {
      ops.push({ type: '-', ai: aOffset + i, text: a[i] });
      i++;
    } else {
      ops.push({ type: '+', bi: bOffset + j, text: b[j] });
      j++;
    }
  }
  while (i < n) ops.push({ type: '-', ai: aOffset + i, text: a[i++] });
  while (j < m) ops.push({ type: '+', bi: bOffset + j, text: b[j++] });
  return ops;
}

// ---------------------------------------------------------------------------
// Server lifecycle
// ---------------------------------------------------------------------------

const children = [];
let shuttingDown = false;

function killChildrenSync() {
  for (const child of children) {
    if (child && child.exitCode === null && !child.killed) {
      try {
        child.kill('SIGKILL');
      } catch {
        /* ignore */
      }
    }
  }
}

async function stopChildren() {
  const alive = children.filter((c) => c && c.exitCode === null);
  for (const child of alive) {
    try {
      child.kill('SIGTERM');
    } catch {
      /* ignore */
    }
  }
  const deadline = Date.now() + 2500;
  while (Date.now() < deadline && children.some((c) => c && c.exitCode === null)) {
    await sleep(50);
  }
  for (const child of children) {
    if (child && child.exitCode === null) {
      try {
        child.kill('SIGKILL');
      } catch {
        /* ignore */
      }
    }
  }
  await sleep(50);
}

function prepareDir(dir) {
  fs.rmSync(dir, { recursive: true, force: true });
  fs.mkdirSync(dir, { recursive: true });
}

// ---------------------------------------------------------------------------
// Mailpit (email capture for the auth mail-flow scenarios)
// ---------------------------------------------------------------------------

async function freePorts(count) {
  const servers = [];
  const ports = [];
  try {
    for (let i = 0; i < count; i++) {
      const srv = net.createServer();
      await new Promise((resolve, reject) => {
        srv.once('error', reject);
        srv.listen(0, '127.0.0.1', resolve);
      });
      ports.push(srv.address().port);
      servers.push(srv);
    }
  } finally {
    for (const srv of servers) {
      await new Promise((resolve) => srv.close(resolve));
    }
  }
  return ports;
}

function parseHostPort(raw, defaultPort) {
  let value = String(raw).trim().replace(/^smtp:\/\//i, '').replace(/\/+$/, '');
  if (value.startsWith('[')) {
    const end = value.indexOf(']');
    const host = value.slice(1, end);
    const rest = value.slice(end + 1);
    const port = rest.startsWith(':') ? Number(rest.slice(1)) : defaultPort;
    return { host, port };
  }
  const idx = value.lastIndexOf(':');
  if (idx > 0 && /^\d+$/.test(value.slice(idx + 1))) {
    return { host: value.slice(0, idx), port: Number(value.slice(idx + 1)) };
  }
  return { host: value, port: defaultPort };
}

async function waitForMailpitApi(apiUrl, child = null, timeoutMs = 15000) {
  const start = Date.now();
  let lastErr = null;
  while (Date.now() - start < timeoutMs) {
    if (child && child.exitCode !== null) {
      throw new Error(`Mailpit exited early (code=${child.exitCode})`);
    }
    try {
      const res = await fetch(`${apiUrl}/api/v1/messages?limit=1`);
      if (res.ok) return;
      lastErr = new Error(`Mailpit HTTP ${res.status}`);
    } catch (err) {
      lastErr = err;
    }
    await sleep(100);
  }
  throw new Error(
    `Timed out waiting for Mailpit API at ${apiUrl}${lastErr ? `: ${lastErr.message}` : ''}`,
  );
}

async function startMailpit() {
  const envSmtp = process.env.E2E_MAILPIT_SMTP;
  const envApi = process.env.E2E_MAILPIT_API;
  if (envSmtp && envApi) {
    const { host, port } = parseHostPort(envSmtp, 1025);
    let apiUrl = String(envApi).trim();
    if (!/^https?:\/\//i.test(apiUrl)) apiUrl = 'http://' + apiUrl;
    apiUrl = apiUrl.replace(/\/+$/, '');
    await waitForMailpitApi(apiUrl);
    return { enabled: true, owned: false, smtpHost: host, smtpPort: port, apiUrl };
  }
  if (envSmtp || envApi) {
    throw new Error('E2E_MAILPIT_SMTP and E2E_MAILPIT_API must be set together');
  }
  const bin = process.env.E2E_MAILPIT_BIN
    ? path.resolve(process.env.E2E_MAILPIT_BIN)
    : path.join(ROOT, 'tmp/tools/mailpit');
  if (!fs.existsSync(bin)) {
    return {
      enabled: false,
      reason: `Mailpit binary not found at ${bin} and E2E_MAILPIT_SMTP/E2E_MAILPIT_API are not set`,
    };
  }
  const [smtpPort, apiPort] = await freePorts(2);
  const dbPath = path.join(ROOT, `tmp/e2e_mailpit${SLOT_SUFFIX}.db`);
  for (const suffix of ['', '-wal', '-shm']) {
    fs.rmSync(dbPath + suffix, { force: true });
  }
  const logPath = path.join(ROOT, `tmp/e2e_mailpit${SLOT_SUFFIX}.log`);
  const logFd = fs.openSync(logPath, 'w');
  const child = spawn(
    bin,
    [
      '--smtp',
      `127.0.0.1:${smtpPort}`,
      '--listen',
      `127.0.0.1:${apiPort}`,
      '--database',
      dbPath,
      '--disable-version-check',
      '--quiet',
    ],
    { cwd: ROOT, stdio: ['ignore', logFd, logFd], env: { ...process.env } },
  );
  fs.closeSync(logFd);
  children.push(child);
  child.on('exit', (code, signal) => {
    if (!shuttingDown) child._e2eExit = { code, signal };
  });
  const apiUrl = `http://127.0.0.1:${apiPort}`;
  try {
    await waitForMailpitApi(apiUrl, child);
  } catch (err) {
    let logTail = '';
    try {
      logTail = fs.readFileSync(logPath, 'utf8').slice(-2000);
    } catch {
      /* ignore */
    }
    throw new Error(`${err.message}\n${logTail}`);
  }
  return { enabled: true, owned: true, smtpHost: '127.0.0.1', smtpPort, apiUrl, dbPath, logPath };
}

async function configureMailSmtp(server, mailpit) {
  const pb = makeClient(server.url);
  await pb.collection('_superusers').authWithPassword(SUPERUSER_EMAIL, SUPERUSER_PASSWORD);
  await pb.settings.update({
    smtp: {
      enabled: true,
      host: mailpit.smtpHost,
      port: mailpit.smtpPort,
      username: '',
      password: '',
      authMethod: '',
      tls: false,
      localName: '',
    },
    meta: {
      senderName: 'Support',
      senderAddress: 'mailflows@example.com',
    },
  });
}

function runUpsert(bin, dir, isCoronet) {
  const args = isCoronet
    ? ['superuser', 'upsert', SUPERUSER_EMAIL, SUPERUSER_PASSWORD, `--dir=${dir}`]
    : ['superuser', 'upsert', SUPERUSER_EMAIL, SUPERUSER_PASSWORD, '--dir', dir];
  const res = spawnSync(bin, args, { cwd: ROOT, encoding: 'utf8' });
  if (res.status !== 0) {
    throw new Error(
      `superuser upsert failed for ${bin}: exit=${res.status}\nstdout: ${res.stdout}\nstderr: ${res.stderr}`,
    );
  }
}

// Provisioning for the Coronet side: the tenant variant of runUpsert above
// (`tenants create` bootstraps <root>/<slug>/ and creates the superuser in it,
// exactly like `superuser upsert --dir=<dir>` does for the single-tenant path).
function runTenantCreate(bin, root, slug) {
  const args = [
    'tenants',
    'create',
    slug,
    `--root=${root}`,
    `--superuser=${SUPERUSER_EMAIL}`,
    `--password=${SUPERUSER_PASSWORD}`,
  ];
  const res = spawnSync(bin, args, { cwd: ROOT, encoding: 'utf8' });
  if (res.status !== 0) {
    throw new Error(
      `tenants create failed for ${bin}: exit=${res.status}\nstdout: ${res.stdout}\nstderr: ${res.stderr}`,
    );
  }
  if (!/superuser created/.test(res.stdout)) {
    throw new Error(
      `tenants create did not report "superuser created" for ${bin}:\n${res.stdout}\n${res.stderr}`,
    );
  }
}

// Subdomain mode needs <slug>.<domain> to resolve to loopback without touching
// system config. `*.localhost` does on this box (verified:
// `node -e "require('dns').lookup('e2e.localhost', console.log)"` and
// `getent ahosts e2e.localhost` both answer with loopback addresses - glibc /
// systemd nss honour RFC 6761 for .localhost). Node's fetch then happy-eyeballs
// to 127.0.0.1, where the servers listen, and sends the Host header
// (`e2e.localhost:<port>`) that the tenant resolver matches on, all derived
// from the URL - no rewriting needed.
// NOTE: the "custom fetch that rewrites the host to 127.0.0.1 and sets Host"
// fallback is deliberately NOT implemented: Node's undici fetch treats `Host`
// as a forbidden header name and silently drops a caller-set value, so that
// fallback would need a node:http-based fetch implementation. If a system ever
// fails this check, pick such a domain / hosts entry instead.
async function assertTenantHostResolves() {
  const host = `${TENANT_SLUG}.${TENANT_DOMAIN}`;
  let addrs;
  try {
    addrs = await dnsLookup(host, { all: true });
  } catch (err) {
    throw new Error(
      `E2E_TENANT_MODE=subdomain: "${host}" does not resolve (${err.code || err.message}). ` +
        `Use an E2E_TENANT_DOMAIN whose <slug>.<domain> resolves to loopback (e.g. "localhost").`,
    );
  }
  const loopback = addrs.filter((a) => a.address === '127.0.0.1' || a.address === '::1');
  if (!loopback.length) {
    throw new Error(
      `E2E_TENANT_MODE=subdomain: "${host}" resolves to ` +
        `${addrs.map((a) => a.address).join(', ')} but not to loopback. ` +
        `Use an E2E_TENANT_DOMAIN whose <slug>.<domain> resolves to loopback (e.g. "localhost").`,
    );
  }
}

function serverArgs(spec) {
  if (!spec.isCoronet) {
    return [
      'serve',
      '--http',
      `127.0.0.1:${spec.port}`,
      '--dir',
      spec.dir,
      '--migrationsDir',
      spec.migrationsDir,
    ];
  }
  if (TENANT_MODE) {
    return [
      'tenants',
      'serve',
      `--mode=${TENANT_MODE}`,
      `--root=${spec.dir}`,
      `--domain=${TENANT_DOMAIN}`,
      `--http=127.0.0.1:${spec.port}`,
    ];
  }
  return ['serve', `--http=127.0.0.1:${spec.port}`, `--dir=${spec.dir}`];
}

// The public base URL for a server: for the tenant side this is the *tenant*
// URL, so every hand-built URL (file URLs, realtime, raw fetches, health) and
// every SDK client derived from it goes through the tenant.
function serverBaseUrl(spec) {
  if (spec.isCoronet && TENANT_MODE === 'prefix') {
    return `http://127.0.0.1:${spec.port}/t/${TENANT_SLUG}`;
  }
  if (spec.isCoronet && TENANT_MODE === 'subdomain') {
    return `http://${TENANT_SLUG}.${TENANT_DOMAIN}:${spec.port}`;
  }
  return `http://127.0.0.1:${spec.port}`;
}

function startServer(spec) {
  const logPath = path.join(ROOT, `tmp/e2e_${spec.label}.log`);
  const logFd = fs.openSync(logPath, 'w');
  const args = serverArgs(spec);
  const child = spawn(spec.bin, args, {
    cwd: ROOT,
    stdio: ['ignore', logFd, logFd],
    env: { ...process.env },
  });
  fs.closeSync(logFd);
  children.push(child);
  child.on('exit', (code, signal) => {
    if (!shuttingDown) {
      // Leave a note; waitForHealth also checks exitCode.
      child._e2eExit = { code, signal };
    }
  });
  return {
    label: spec.label,
    binary: spec.bin,
    port: spec.port,
    dir: spec.dir,
    url: serverBaseUrl(spec),
    logPath,
    child,
  };
}

async function waitForHealth(server, timeoutMs = 30000) {
  const start = Date.now();
  let lastErr = null;
  while (Date.now() - start < timeoutMs) {
    if (server.child.exitCode !== null) {
      let logTail = '';
      try {
        logTail = fs.readFileSync(server.logPath, 'utf8').slice(-2000);
      } catch {
        /* ignore */
      }
      throw new Error(
        `Server ${server.label} exited early (code=${server.child.exitCode}, signal=${server.child.signalCode})\n${logTail}`,
      );
    }
    try {
      const res = await fetch(`${server.url}/api/health`);
      if (res.ok) {
        const body = await res.json().catch(() => null);
        if (body && body.code === 200) return;
      }
      lastErr = new Error(`health HTTP ${res.status}`);
    } catch (err) {
      lastErr = err;
    }
    await sleep(100);
  }
  let logTail = '';
  try {
    logTail = fs.readFileSync(server.logPath, 'utf8').slice(-2000);
  } catch {
    /* ignore */
  }
  throw new Error(
    `Timed out waiting for ${server.label} at ${server.url}/api/health: ${lastErr?.message}\n${logTail}`,
  );
}

// ---------------------------------------------------------------------------
// Clients and context
// ---------------------------------------------------------------------------

function makeClient(baseUrl) {
  const pb = new PocketBase(baseUrl, new BaseAuthStore());
  pb.autoCancellation(false);
  // Ensure separate mutating requests get distinct millisecond timestamps, so
  // first-seen date normalization is deterministic across fresh servers.
  pb.beforeSend = async (url, options) => {
    const method = (options?.method || 'GET').toUpperCase();
    if (method !== 'GET' && method !== 'HEAD' && method !== 'OPTIONS') {
      await sleep(5);
    }
    return { url, options };
  };
  return pb;
}

function makeCtx(server, mail) {
  const ctx = {
    baseUrl: server.url,
    mail,
    superuserEmail: SUPERUSER_EMAIL,
    superuserPassword: SUPERUSER_PASSWORD,
    sleep,
    guest() {
      return makeClient(server.url);
    },
    async newClient() {
      return makeClient(server.url);
    },
    async superuser() {
      const client = makeClient(server.url);
      await client.collection('_superusers').authWithPassword(
        SUPERUSER_EMAIL,
        SUPERUSER_PASSWORD,
      );
      return client;
    },
    async capture(fn) {
      try {
        return await fn();
      } catch (err) {
        return errorToJson(err);
      }
    },
    async waitFor(check, { timeout = 5000, interval = 50 } = {}) {
      const start = Date.now();
      let last;
      while (Date.now() - start < timeout) {
        last = await check();
        if (last) return last;
        await sleep(interval);
      }
      throw new Error(`waitFor timed out after ${timeout}ms`);
    },
    withTimeout(promise, ms, label = 'operation') {
      let timer;
      const timeoutPromise = new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error(`${label} timed out after ${ms}ms`)), ms);
      });
      return Promise.race([promise, timeoutPromise]).finally(() => clearTimeout(timer));
    },
  };
  return ctx;
}

// ---------------------------------------------------------------------------
// Scenario execution
// ---------------------------------------------------------------------------

async function runOneSide(scenario, server, mail) {
  const normalized = { ok: false, text: null, error: null, raw: null };
  let pb;
  try {
    pb = makeClient(server.url);
    await pb.collection('_superusers').authWithPassword(SUPERUSER_EMAIL, SUPERUSER_PASSWORD);
    const ctx = makeCtx(server, mail);
    let result;
    let timeoutId;
    try {
      result = await Promise.race([
        scenario.run(pb, ctx),
        new Promise((_, reject) => {
          timeoutId = setTimeout(
            () => reject(new Error(`scenario timed out after ${scenario.timeoutMs || 30000}ms`)),
            scenario.timeoutMs || 30000,
          );
        }),
      ]);
    } catch (err) {
      // A scenario call can legitimately fail with an API error on one server
      // and succeed on the other. Record it as {status, response} so it is a
      // comparable DIFF instead of a harness ERROR.
      if (err instanceof ClientResponseError || err?.name?.startsWith?.('ClientResponseError')) {
        result = { status: err.status, response: err.response };
      } else {
        throw err;
      }
    } finally {
      clearTimeout(timeoutId);
    }
    const sortedSanitized = deepSortAndSanitize(
      result === undefined ? null : JSON.parse(JSON.stringify(result)),
    );
    normalized.raw = sortedSanitized;
    normalized.text = JSON.stringify(normalizeResult(sortedSanitized), null, 2);
    normalized.ok = true;
  } catch (err) {
    normalized.error = err instanceof Error ? `${err.name}: ${err.message}\n${err.stack || ''}` : String(err);
  }
  return normalized;
}

async function main() {
  const startedAt = Date.now();
  if (TENANT_MODE && !['prefix', 'subdomain'].includes(TENANT_MODE)) {
    throw new Error(
      `E2E_TENANT_MODE must be empty, "prefix" or "subdomain" (got "${TENANT_MODE}")`,
    );
  }
  if (TENANT_MODE && SELF) {
    throw new Error('E2E_TENANT_MODE has no meaning with --self (no Coronet side); unset one of them');
  }
  if (TENANT_MODE === 'subdomain') {
    await assertTenantHostResolves();
  }
  const acceptedDiffs = loadAcceptedDiffs();
  const refServerSpec = {
    label: 'ref',
    bin: REF_BIN,
    isCoronet: false,
    port: PORT_BASE,
    dir: REF_DIR,
    migrationsDir: REF_MIGRATIONS_DIR,
  };
  const secondSpec = SELF
    ? {
        label: 'ref2',
        bin: REF_BIN,
        isCoronet: false,
        port: PORT_BASE + 2,
        dir: REF2_DIR,
        migrationsDir: REF2_MIGRATIONS_DIR,
      }
    : {
        label: 'nb',
        bin: NB_BIN,
        isCoronet: true,
        port: PORT_BASE + 1,
        dir: NB_DIR,
        migrationsDir: null,
      };

  // Fresh directories and superusers before serving.
  for (const spec of [refServerSpec, secondSpec]) {
    prepareDir(spec.dir);
    if (spec.migrationsDir) prepareDir(spec.migrationsDir);
  }

  if (!fs.existsSync(REF_BIN)) throw new Error(`Missing reference binary: ${REF_BIN}`);
  if (!SELF && !fs.existsSync(NB_BIN)) throw new Error(`Missing Coronet binary: ${NB_BIN}`);

  runUpsert(refServerSpec.bin, refServerSpec.dir, refServerSpec.isCoronet);
  if (TENANT_MODE) {
    runTenantCreate(secondSpec.bin, secondSpec.dir, TENANT_SLUG);
  } else {
    runUpsert(secondSpec.bin, secondSpec.dir, secondSpec.isCoronet);
  }

  const servers = [startServer(refServerSpec), startServer(secondSpec)];
  await Promise.all(servers.map((s) => waitForHealth(s)));

  // Mailpit is optional: when available, reconfigure both targets' SMTP
  // settings to point at it and expose per-target capture helpers on ctx.mail.
  const mailpit = await startMailpit();
  const mailByLabel = new Map();
  if (mailpit.enabled) {
    const runId = `${process.pid.toString(36)}${Date.now().toString(36)}`;
    for (const server of servers) {
      mailByLabel.set(
        server.label,
        createMailHelper({ apiUrl: mailpit.apiUrl, target: server.label, runId }),
      );
    }
    await Promise.all(servers.map((server) => configureMailSmtp(server, mailpit)));
  }

  // Load scenarios sorted by filename.
  const scenariosDir = path.join(__dirname, 'scenarios');
  const files = fs
    .readdirSync(scenariosDir)
    .filter((f) => f.endsWith('.mjs'))
    .sort();
  const scenarios = [];
  for (const file of files) {
    const mod = await import(pathToFileURL(path.join(scenariosDir, file)).href);
    if (typeof mod.name !== 'string' || !mod.name) {
      throw new Error(`Scenario ${file} must export a non-empty string "name"`);
    }
    if (typeof mod.run !== 'function') {
      throw new Error(`Scenario ${file} must export a "run" function`);
    }
    if (ONLY && !mod.name.includes(ONLY) && !file.includes(ONLY)) continue;
    scenarios.push({ ...mod, file });
  }
  if (!scenarios.length) throw new Error('No scenarios found');

  const results = [];
  const compactLines = [];
  const reportLines = [];

  const serverNames = [servers[0].label, servers[1].label];
  reportLines.push(`Coronet differential e2e report`);
  reportLines.push(`mode: ${SELF ? 'self (ref vs ref)' : 'differential (ref vs coronet)'}`);
  reportLines.push(
    `tenant mode: ${
      TENANT_MODE
        ? `${TENANT_MODE} (slug ${TENANT_SLUG}, coronet side is \`coronet tenants serve\`, base URL ${servers[1].url})`
        : "none (coronet side is single-tenant `coronet serve`)"
    }`,
  );
  reportLines.push(
    `servers: ${servers[0].label}=${servers[0].url} (${REF_BIN}), ${servers[1].label}=${servers[1].url} (${secondSpec.bin})`,
  );
  reportLines.push(
    `mailpit: ${
      mailpit.enabled
        ? `${mailpit.apiUrl} (smtp ${mailpit.smtpHost}:${mailpit.smtpPort}, ${
            mailpit.owned ? 'spawned' : 'external'
          })`
        : `unavailable (${mailpit.reason})`
    }`,
  );
  reportLines.push(`scenarios: ${scenarios.length}`);
  reportLines.push(`accepted-diffs allowlist: ${path.relative(ROOT, ACCEPTED_DIFFS_PATH)}`);
  reportLines.push('');

  const staleAccepted = [];
  for (let i = 0; i < scenarios.length; i++) {
    const scenario = scenarios[i];
    const idx = String(i + 1).padStart(2, '0');
    if (scenario.requiresMail && !mailpit.enabled) {
      const line = `${'SKIP'.padEnd(8)} ${idx} ${scenario.name}`;
      compactLines.push(line);
      reportLines.push(line, `skipped: ${mailpit.reason}`, '');
      results.push({
        scenario,
        status: 'SKIP',
        diff: '',
        errorText: '',
        acceptedReason: null,
        left: null,
        right: null,
      });
      continue;
    }
    const left = await runOneSide(scenario, servers[0], mailByLabel.get(servers[0].label));
    const right = await runOneSide(scenario, servers[1], mailByLabel.get(servers[1].label));

    let status;
    let diff = '';
    let errorText = '';
    let acceptedReason = null;

    if (!left.ok || !right.ok) {
      status = 'ERROR';
      if (!left.ok) errorText += `[${serverNames[0]}] ${left.error}\n`;
      if (!right.ok) errorText += `[${serverNames[1]}] ${right.error}\n`;
    } else if (left.text === right.text) {
      status = 'PASS';
    } else {
      diff = diffLines(left.text, right.text);
      if (Object.hasOwn(acceptedDiffs, scenario.name)) {
        status = 'ACCEPTED';
        acceptedReason = acceptedDiffs[scenario.name];
      } else {
        status = 'DIFF';
      }
    }

    if (
      !SELF &&
      status === 'PASS' &&
      Object.hasOwn(acceptedDiffs, scenario.name)
    ) {
      staleAccepted.push(
        `${scenario.name}: scenario passed (no longer diffs); remove it from tests/e2e/accepted-diffs.json`,
      );
    }
    results.push({ scenario, status, diff, errorText, acceptedReason, left, right });

    const line = `${status.padEnd(8)} ${idx} ${scenario.name}`;
    compactLines.push(line);
    reportLines.push(line);
    if (status === 'ACCEPTED') {
      compactLines.push(`      accepted: ${acceptedReason}`);
      reportLines.push(`accepted: ${acceptedReason}`);
      reportLines.push(diff);
    } else if (status === 'DIFF') {
      const diffArr = diff.split('\n');
      const shown = diffArr.slice(0, 40);
      compactLines.push(...shown.map((l) => `      ${l}`));
      if (diffArr.length > shown.length) {
        compactLines.push(`      ... (${diffArr.length - shown.length} more diff lines in report)`);
      }
      reportLines.push(diff);
    } else if (status === 'ERROR') {
      const errLines = errorText.trimEnd().split('\n').slice(0, 20);
      compactLines.push(...errLines.map((l) => `      ${l}`));
      reportLines.push(errorText.trimEnd());
    }
    reportLines.push('');
  }

  // In a full run, flag allowlist entries that don't correspond to any loaded
  // scenario either (a removed/renamed scenario). With --only a subset ran, so
  // absence just means "not executed", not stale.
  if (!SELF && !ONLY) {
    const loadedNames = new Set(scenarios.map((s) => s.name));
    for (const name of Object.keys(acceptedDiffs)) {
      if (!loadedNames.has(name)) {
        staleAccepted.push(
          `${name}: no scenario with that name exists; remove it from tests/e2e/accepted-diffs.json`,
        );
      }
    }
  }

  const counts = { pass: 0, accepted: 0, diff: 0, error: 0, skip: 0 };
  for (const r of results) counts[r.status.toLowerCase()]++;

  if (staleAccepted.length) {
    compactLines.push('');
    for (const entry of staleAccepted) compactLines.push(`STALE    ${entry}`);
    reportLines.push('STALE ACCEPTED ENTRIES');
    for (const entry of staleAccepted) reportLines.push(`- ${entry}`);
    reportLines.push('');
  }

  const summary = `${counts.pass} passed, ${counts.accepted} accepted, ${counts.diff} diff, ${counts.error} error, ${counts.skip} skipped (${results.length} scenarios)`;
  const summaryLine = `${SELF ? 'SELF-CHECK' : 'DIFFERENTIAL'} SUMMARY: ${summary}`;
  compactLines.push('');
  compactLines.push(summaryLine);
  reportLines.push('SUMMARY');
  reportLines.push(summaryLine);
  reportLines.push(`elapsed: ${((Date.now() - startedAt) / 1000).toFixed(2)}s`);

  fs.writeFileSync(REPORT_PATH, reportLines.join('\n') + '\n', 'utf8');
  console.log(compactLines.join('\n'));
  console.log(`Full report: ${path.relative(ROOT, REPORT_PATH)}`);

  return counts;
}

let exitCode = 0;
const shutdown = async (code, message) => {
  if (shuttingDown) return;
  shuttingDown = true;
  if (message) console.error(message);
  await stopChildren();
  process.exit(code);
};

process.on('exit', () => {
  shuttingDown = true;
  killChildrenSync();
});
process.on('SIGINT', () => {
  shutdown(130, '\nInterrupted; stopping servers...');
});
process.on('SIGTERM', () => {
  shutdown(143, '\nTerminated; stopping servers...');
});
process.on('uncaughtException', (err) => {
  shutdown(1, `Uncaught exception: ${err?.stack || err}`);
});
process.on('unhandledRejection', (err) => {
  shutdown(1, `Unhandled rejection: ${err?.stack || err}`);
});

try {
  const counts = await main();
  shuttingDown = true;
  await stopChildren();
  // Both modes fail CI on unaccepted DIFFs or harness/scenario ERRORs; accepted
  // allowlisted diffs do not affect the exit code.
  if (counts.diff > 0 || counts.error > 0) exitCode = 1;
} catch (err) {
  console.error(err?.stack || String(err));
  shuttingDown = true;
  await stopChildren();
  exitCode = 1;
}
process.exit(exitCode);
