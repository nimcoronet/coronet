import { createUser } from '../lib/helpers.mjs';

export const name = 'users_auth_refresh';

export async function run(pb, ctx) {
  const email = 'users_refresh@example.com';
  await createUser(pb, email, 'password123');
  const client = ctx.guest();
  const auth = await client.collection('users').authWithPassword(email, 'password123');
  const refreshed = await client.collection('users').authRefresh();
  const guest = ctx.guest();
  const refreshAsGuest = await ctx.capture(() => guest.collection('users').authRefresh());
  const refreshedRecord = client.authStore.record;
  return {
    auth,
    refreshed,
    tokenChanged: auth.token !== refreshed.token,
    refreshedRecord,
    refreshAsGuest,
  };
}
