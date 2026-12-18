export const name = 'batch_disabled_error';

export async function run(pb, ctx) {
  const settings = await pb.settings.getAll();
  const batch = pb.createBatch();
  batch.collection('users').create({
    email: 'batch_disabled@example.com',
    password: 'password123',
    passwordConfirm: 'password123',
  });
  const error = await ctx.capture(() => batch.send());
  const matchingUsers = await pb.collection('users').getFullList({
    filter: "email = 'batch_disabled@example.com'",
  });
  return {
    batchEnabledDefault: settings.batch.enabled,
    error,
    matchingUsers: matchingUsers.length,
  };
}
