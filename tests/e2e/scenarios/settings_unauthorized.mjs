import { createUser, signInUser } from '../lib/helpers.mjs';

export const name = 'settings_unauthorized';

export async function run(pb, ctx) {
  const email = 'settings_guard@example.com';
  await createUser(pb, email);
  const { client: user } = await signInUser(ctx, email);
  const guest = ctx.guest();
  return {
    guestGet: await ctx.capture(() => guest.settings.getAll()),
    guestUpdate: await ctx.capture(() => guest.settings.update({ meta: { appName: 'Nope' } })),
    userGet: await ctx.capture(() => user.settings.getAll()),
    userUpdate: await ctx.capture(() => user.settings.update({ meta: { appName: 'Nope' } })),
  };
}
