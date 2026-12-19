// Mailpit capture helpers for the email-driven auth scenarios.
//
// Each target (reference / Coronet / second reference) gets a distinct
// plus-tag suffix in every recipient address so the two servers' messages
// never mix, even when they share one Mailpit instance or an already-running
// CI service container. The suffix is stripped again by `canonical` /
// `canonicalize` before results are compared.

import { sleep } from './helpers.mjs';

const MAIL_DOMAIN = 'mailflows.test';

export function createMailHelper({ apiUrl, target, runId }) {
  const apiBase = String(apiUrl).replace(/\/+$/, '');
  const suffix = `${runId}-${target}`;

  function address(local) {
    return `${local}+${suffix}@${MAIL_DOMAIN}`;
  }

  function canonical(value) {
    if (typeof value !== 'string') return value;
    return value.replace(/\+[A-Za-z0-9._-]+@mailflows\.test/g, `@${MAIL_DOMAIN}`);
  }

  function canonicalize(value) {
    if (typeof value === 'string') return canonical(value);
    if (Array.isArray(value)) return value.map((item) => canonicalize(item));
    if (value && typeof value === 'object') {
      const out = {};
      for (const [key, item] of Object.entries(value)) out[key] = canonicalize(item);
      return out;
    }
    return value;
  }

  async function listMessages() {
    const res = await fetch(`${apiBase}/api/v1/messages?limit=500`, {
      headers: { Accept: 'application/json' },
    });
    if (!res.ok) throw new Error(`Mailpit list HTTP ${res.status}`);
    const body = await res.json();
    return Array.isArray(body.messages) ? body.messages : [];
  }

  async function getMessage(id) {
    const res = await fetch(`${apiBase}/api/v1/message/${encodeURIComponent(id)}`, {
      headers: { Accept: 'application/json' },
    });
    if (!res.ok) throw new Error(`Mailpit message ${id} HTTP ${res.status}`);
    return res.json();
  }

  function recipientsOf(summary) {
    const raw = summary.To || summary.to || [];
    const list = Array.isArray(raw) ? raw : [raw];
    return list.map((item) => {
      if (typeof item === 'string') return item;
      return item.Address || item.address || '';
    });
  }

  async function waitFor({ to, subjectIncludes, timeoutMs = 15000, intervalMs = 100 }) {
    const start = Date.now();
    let lastErr = null;
    const wantedTo = to ? String(to).toLowerCase() : '';
    const wantedSubject = subjectIncludes || '';
    while (Date.now() - start < timeoutMs) {
      try {
        const messages = await listMessages();
        const match = messages.find((summary) => {
          const toOk =
            !wantedTo ||
            recipientsOf(summary).some((addr) => addr.toLowerCase() === wantedTo);
          if (!toOk) return false;
          if (!wantedSubject) return true;
          return String(summary.Subject || '').includes(wantedSubject);
        });
        if (match) return await getMessage(match.ID);
      } catch (err) {
        lastErr = err;
      }
      await sleep(intervalMs);
    }
    throw new Error(
      `Timed out waiting for mail to=${to || '*'} subjectIncludes=${
        wantedSubject || '*'
      }${lastErr ? ` (${lastErr.message})` : ''}`,
    );
  }

  function extractTokenFromLink(messageOrBody, route) {
    const body =
      typeof messageOrBody === 'string'
        ? messageOrBody
        : `${messageOrBody?.HTML || ''}\n${messageOrBody?.Text || ''}`;
    if (route) {
      const re = new RegExp(`/${route}/([A-Za-z0-9._~-]+)`);
      const found = body.match(re);
      if (found) return decodeURIComponent(found[1]);
    }
    const jwt = body.match(/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/);
    if (jwt) return jwt[0];
    throw new Error(`Could not find token${route ? ` for route ${route}` : ''} in mail body`);
  }

  function extractOTP(messageOrBody, length = 8) {
    const body =
      typeof messageOrBody === 'string'
        ? messageOrBody
        : `${messageOrBody?.HTML || ''}\n${messageOrBody?.Text || ''}`;
    const strong = body.match(/<strong>\s*(\d+)\s*<\/strong>/i);
    if (strong) return strong[1];
    const plain = body
      .replace(/<head[\s\S]*?<\/head>/gi, ' ')
      .replace(/<style[\s\S]*?<\/style>/gi, ' ')
      .replace(/<[^>]+>/g, ' ')
      .replace(/\s+/g, ' ');
    const code = plain.match(new RegExp(`\\b\\d{${length}}\\b`));
    if (code) return code[0];
    throw new Error(`Could not find ${length}-digit OTP in mail body`);
  }

  function bodyText(messageOrBody) {
    const msg =
      typeof messageOrBody === 'string'
        ? { HTML: messageOrBody, Text: '' }
        : messageOrBody || {};
    if (typeof msg.Text === 'string' && msg.Text.trim()) return msg.Text.trim();
    return String(msg.HTML || '')
      .replace(/<head[\s\S]*?<\/head>/gi, ' ')
      .replace(/<style[\s\S]*?<\/style>/gi, ' ')
      .replace(/<script[\s\S]*?<\/script>/gi, ' ')
      .replace(/<br\s*\/?>/gi, '\n')
      .replace(/<\/(?:p|div|h[1-6]|li|tr)>/gi, '\n')
      .replace(/<[^>]+>/g, ' ')
      .replace(/&nbsp;/gi, ' ')
      .replace(/&#34;/g, '"')
      .replace(/&#39;/g, "'")
      .replace(/&lt;/gi, '<')
      .replace(/&gt;/gi, '>')
      .replace(/&amp;/gi, '&')
      .replace(/[ \t]+/g, ' ')
      .replace(/\s*\n\s*/g, '\n')
      .trim();
  }

  function normalizeMailContent(value, appUrl) {
    let text = String(value || '');
    if (appUrl) text = text.split(appUrl).join('__APP_URL__');
    text = text.replace(
      /eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/g,
      '__TOKEN__',
    );
    return canonical(text);
  }

  return {
    apiBase,
    target,
    suffix,
    address,
    canonical,
    canonicalize,
    waitFor,
    extractTokenFromLink,
    extractOTP,
    bodyText,
    normalizeMailContent,
  };
}
