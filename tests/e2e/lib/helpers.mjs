// Shared helpers for scenarios (all use the official PocketBase JS SDK).

export const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

export async function makeCollection(pb, name, fields = [], extra = {}) {
  return pb.collections.create({
    name,
    type: 'base',
    fields,
    ...extra,
  });
}

export async function makeAuthCollection(pb, name, fields = [], extra = {}) {
  return pb.collections.create({
    name,
    type: 'auth',
    fields,
    ...extra,
  });
}

export async function createUser(pb, email, password = 'password123', extra = {}) {
  return pb.collection('users').create({
    email,
    password,
    passwordConfirm: password,
    ...extra,
  });
}

export async function signInUser(ctx, email, password = 'password123') {
  const client = ctx.guest();
  const auth = await client.collection('users').authWithPassword(email, password);
  return { client, auth };
}

export async function signedInCustomAuth(ctx, collection, identity, password) {
  const client = ctx.guest();
  const auth = await client.collection(collection).authWithPassword(identity, password);
  return { client, auth };
}

export function brief(items, keys) {
  return items.map((item) => {
    const out = {};
    for (const key of keys) out[key] = item[key];
    return out;
  });
}

export async function fetchResult(url, options = {}) {
  const res = await fetch(url, options);
  const buf = Buffer.from(await res.arrayBuffer());
  const contentType = res.headers.get('content-type');
  const result = {
    status: res.status,
    contentType,
    contentDisposition: res.headers.get('content-disposition'),
    cacheControl: res.headers.get('cache-control'),
    contentSecurityPolicy: res.headers.get('content-security-policy'),
    contentLength: buf.length,
  };
  if ((contentType || '').includes('application/json') || (contentType || '').startsWith('text/')) {
    result.text = buf.toString('utf8');
  } else {
    // Only compare a lightweight fingerprint for binary responses.
    result.sha256 = await crypto.subtle.digest('SHA-256', buf).then((h) =>
      Array.from(new Uint8Array(h))
        .map((b) => b.toString(16).padStart(2, '0'))
        .join(''),
    );
  }
  return result;
}

export const PNG_1X1_BASE64 =
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
