import { createUser } from '../lib/helpers.mjs';

export const name = 'users_auth_disabled_password';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'users_no_password',
    type: 'auth',
    passwordAuth: { enabled: false, identityFields: ['email'] },
  });
  const rec = await pb.collection('users_no_password').create({
    email: 'nopassword@example.com',
    password: 'password123',
    passwordConfirm: 'password123',
  });
  const guest = ctx.guest();
  const auth = await ctx.capture(() =>
    guest.collection('users_no_password').authWithPassword('nopassword@example.com', 'password123'),
  );
  const reset = await ctx.capture(() =>
    guest.collection('users_no_password').requestPasswordReset('nopassword@example.com'),
  );
  const methods = await guest.collection('users_no_password').listAuthMethods();
  return { rec, auth, reset, methods };
}
