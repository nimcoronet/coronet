import { createUser } from '../lib/helpers.mjs';

export const name = 'users_request_verification';

export async function run(pb, ctx) {
  const email = 'users_verify@example.com';
  await createUser(pb, email, 'password123', { verified: false });
  const guest = ctx.guest();
  const first = await ctx.capture(() => guest.collection('users').requestVerification(email));
  const second = await ctx.capture(() => guest.collection('users').requestVerification(email));
  const unknown = await ctx.capture(() =>
    guest.collection('users').requestVerification('users_verify_missing@example.com'),
  );
  const invalidEmail = await ctx.capture(() =>
    guest.collection('users').requestVerification('not-an-email'),
  );
  return { first, second, unknown, invalidEmail };
}
