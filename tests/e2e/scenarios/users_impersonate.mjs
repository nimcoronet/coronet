import { createUser, signInUser } from '../lib/helpers.mjs';

export const name = 'users_impersonate';

export async function run(pb, ctx) {
  const email = 'users_impersonate@example.com';
  const user = await createUser(pb, email, 'password123', { name: 'Impersonated' });
  const { client: userClient } = await signInUser(ctx, email);

  const impersonatedClient = await pb.collection('users').impersonate(user.id, 0);
  const impersonatedRecord = impersonatedClient.authStore.record;
  const ownGet = await impersonatedClient.collection('users').getOne(user.id);
  const refreshed = await impersonatedClient.collection('users').authRefresh();

  const guest = ctx.guest();
  const guestImpersonate = await ctx.capture(() =>
    guest.collection('users').impersonate(user.id, 0),
  );
  const userImpersonate = await ctx.capture(() =>
    userClient.collection('users').impersonate(user.id, 0),
  );
  const negativeDuration = await ctx.capture(() =>
    pb.send(`/api/collections/users/impersonate/${user.id}`, {
      method: 'POST',
      body: { duration: -5 },
    }),
  );
  const missingRecord = await ctx.capture(() =>
    pb.collection('users').impersonate('missing12345678', 0),
  );
  return {
    user,
    impersonatedRecord,
    ownGet,
    refreshed: { record: refreshed.record, token: refreshed.token },
    staticTokenUnchanged: refreshed.token === impersonatedClient.authStore.token,
    guestImpersonate,
    userImpersonate,
    negativeDuration,
    missingRecord,
  };
}
