import { createUser } from '../lib/helpers.mjs';

export const name = 'users_request_password_reset';

export async function run(pb, ctx) {
  const email = 'users_reset@example.com';
  await createUser(pb, email, 'password123');
  const guest = ctx.guest();
  const first = await ctx.capture(() => guest.collection('users').requestPasswordReset(email));
  const second = await ctx.capture(() => guest.collection('users').requestPasswordReset(email));
  const unknown = await ctx.capture(() =>
    guest.collection('users').requestPasswordReset('users_reset_missing@example.com'),
  );
  const invalidEmail = await ctx.capture(() =>
    guest.collection('users').requestPasswordReset('not-an-email'),
  );
  return { first, second, unknown, invalidEmail };
}
