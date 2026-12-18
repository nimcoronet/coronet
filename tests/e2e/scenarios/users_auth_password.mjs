import { createUser } from '../lib/helpers.mjs';

export const name = 'users_auth_password';

export async function run(pb, ctx) {
  const email = 'users_auth_password@example.com';
  const password = 'password123';
  await createUser(pb, email, password, { name: 'Password User', emailVisibility: false });

  const client = ctx.guest();
  const auth = await client.collection('users').authWithPassword(email, password);
  const storeRecord = client.authStore.record;
  const storeIsAuthRecord = client.authStore.isAuthRecord;
  const storeIsSuperuser = client.authStore.isSuperuser;
  return { auth, storeRecord, storeIsAuthRecord, storeIsSuperuser };
}
