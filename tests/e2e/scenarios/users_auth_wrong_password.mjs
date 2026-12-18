import { createUser } from '../lib/helpers.mjs';

export const name = 'users_auth_wrong_password';

export async function run(pb, ctx) {
  const email = 'users_wrong@example.com';
  await createUser(pb, email, 'password123');
  const client = ctx.guest();
  const wrongPassword = await ctx.capture(() =>
    client.collection('users').authWithPassword(email, 'wrongpass'),
  );
  const unknownEmail = await ctx.capture(() =>
    client.collection('users').authWithPassword('users_unknown@example.com', 'password123'),
  );
  const invalidIdentityField = await ctx.capture(() =>
    pb.send('/api/collections/users/auth-with-password', {
      method: 'POST',
      body: { identity: email, password: 'password123', identityField: 'name' },
    }),
  );
  return { wrongPassword, unknownEmail, invalidIdentityField, token: client.authStore.token };
}
