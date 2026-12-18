export const name = 'superuser_auth_password';

export async function run(pb, ctx) {
  const guest = ctx.guest();
  const auth = await guest.collection('_superusers').authWithPassword(
    ctx.superuserEmail,
    ctx.superuserPassword,
  );
  return {
    auth,
    isSuperuser: guest.authStore.isSuperuser,
    record: guest.authStore.record,
  };
}
