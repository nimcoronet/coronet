export const name = 'users_username_identity';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'users_username',
    type: 'auth',
    fields: [{ name: 'username', type: 'text' }],
    indexes: [
      'CREATE UNIQUE INDEX `idx_users_username_username` ON `users_username` (`username`)',
    ],
    passwordAuth: { enabled: true, identityFields: ['username'] },
  });
  const created = await pb.collection('users_username').create({
    email: 'users_username@example.com',
    username: 'alice',
    password: 'password123',
    passwordConfirm: 'password123',
  });
  const guest = ctx.guest();
  const byUsername = await ctx.capture(() =>
    guest.collection('users_username').authWithPassword('alice', 'password123'),
  );
  const byEmail = await ctx.capture(() =>
    guest.collection('users_username').authWithPassword('users_username@example.com', 'password123'),
  );
  const methods = await guest.collection('users_username').listAuthMethods();
  return { created, byUsername, byEmail, methods };
}
