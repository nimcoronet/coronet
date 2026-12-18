export const name = 'fix-request_fields_and_content_types';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'fix_req_pick',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'html', type: 'editor' },
    ],
  });
  await pb.collection('fix_req_pick').create({
    title: 'Sample',
    html: '<p>Some <b>html</b> body text here</p>',
  });
  const picked = await pb.collection('fix_req_pick').getList(1, 10, {
    fields: 'id,html:excerpt(10,true)',
  });

  const token = pb.authStore.token;
  const raw = async (url, options = {}) => {
    const headers = { ...(options.headers || {}) };
    if (token) headers.Authorization = token;
    const res = await fetch(ctx.baseUrl + url, { ...options, headers });
    const text = await res.text();
    let body = text;
    try {
      body = JSON.parse(text);
    } catch {
      /* keep text */
    }
    return { status: res.status, body };
  };

  const invalidFields = await raw(
    '/api/collections?fields=name:unknown(1)',
  );

  await pb.collections.create({
    name: 'fix_req_auth',
    type: 'auth',
    otp: { enabled: true, duration: 180, length: 8 },
  });

  const collectionXml = await raw('/api/collections', {
    method: 'POST',
    headers: { 'Content-Type': 'text/xml' },
    body: '<root><name>xmlcol</name><type>base</type></root>',
  });
  const recordXml = await raw('/api/collections/fix_req_pick/records', {
    method: 'POST',
    headers: { 'Content-Type': 'text/xml' },
    body: '<root><title>xml title</title></root>',
  });
  const recordUnsupported = await raw(
    '/api/collections/fix_req_pick/records',
    {
      method: 'POST',
      headers: { 'Content-Type': 'text/plain' },
      body: 'hello',
    },
  );
  const authUnsupported = await raw(
    '/api/collections/fix_req_auth/request-otp',
    {
      method: 'POST',
      headers: { 'Content-Type': 'text/plain' },
      body: 'hello',
    },
  );
  const otpInvalid = await raw(
    '/api/collections/fix_req_auth/auth-with-otp',
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ otpId: 'missing', password: '123456' }),
    },
  );
  const settingsUnsupported = await raw('/api/settings', {
    method: 'PATCH',
    headers: { 'Content-Type': 'text/plain' },
    body: 'hello',
  });

  return {
    picked,
    invalidFields,
    collectionXml,
    recordXml,
    recordUnsupported,
    authUnsupported,
    otpInvalid,
    settingsUnsupported,
  };
}
