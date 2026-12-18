export const name = 'fix_auth_oauth2_redirect';

function normalizeHtml(html) {
  return String(html || '').replace(
    /assets\/index-[A-Za-z0-9_-]+\.css/g,
    'assets/index-HASH.css',
  );
}

export async function run(pb, ctx) {
  const messages = [];
  let unsub = null;
  let success = null;
  let failure = null;
  let state = '';
  try {
    unsub = await ctx.withTimeout(
      pb.realtime.subscribe('@oauth2', (data) => {
        messages.push(data);
      }),
      7000,
      'oauth2 realtime subscribe',
    );
    state = pb.realtime.clientId;

    const res = await ctx.withTimeout(
      fetch(`${ctx.baseUrl}/api/oauth2-redirect?state=${encodeURIComponent(state)}&code=x`),
      7000,
      'oauth2 redirect request',
    );
    const html = await res.text();
    await ctx.waitFor(() => messages.length >= 1, { timeout: 5000 });

    success = {
      status: res.status,
      contentType: res.headers.get('content-type'),
      html: normalizeHtml(html),
      message: messages[0] || null,
      stateMatches: state.length > 0,
    };
  } catch (err) {
    success = {
      error: err?.message || String(err),
      stateLen: state.length,
      messages,
    };
  } finally {
    if (unsub) {
      try {
        await unsub();
      } catch {
        /* ignore */
      }
    }
    try {
      await pb.realtime.unsubscribe();
    } catch {
      /* ignore */
    }
  }

  try {
    const res = await fetch(`${ctx.baseUrl}/api/oauth2-redirect?state=missing&code=x`);
    const html = await res.text();
    failure = {
      status: res.status,
      contentType: res.headers.get('content-type'),
      html: normalizeHtml(html),
    };
  } catch (err) {
    failure = { error: err?.message || String(err) };
  }

  return { success, failure };
}
