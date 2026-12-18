export const name = 'superuser_auth_wrong_password';

export async function run(pb, ctx) {
  const guest = ctx.guest();
  const wrongPassword = await ctx.capture(() =>
    guest.collection('_superusers').authWithPassword(ctx.superuserEmail, 'wrong-password'),
  );
  const unknownIdentity = await ctx.capture(() =>
    guest.collection('_superusers').authWithPassword('nobody@example.com', 'wrong-password'),
  );
  return { wrongPassword, unknownIdentity, tokenAfterFailure: guest.authStore.token };
}
