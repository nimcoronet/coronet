export const name = 'users_auth_methods';

export async function run(pb, ctx) {
  const guest = ctx.guest();
  const usersMethods = await guest.collection('users').listAuthMethods();
  await pb.collections.create({
    name: 'users_methods_noauth',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  const nonAuth = await ctx.capture(() =>
    guest.collection('users_methods_noauth').listAuthMethods(),
  );
  const missing = await ctx.capture(() =>
    guest.collection('users_methods_missing').listAuthMethods(),
  );
  return { usersMethods, nonAuth, missing };
}
