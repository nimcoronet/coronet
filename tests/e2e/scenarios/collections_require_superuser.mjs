import { createUser, signInUser } from '../lib/helpers.mjs';

export const name = 'collections_require_superuser';

export async function run(pb, ctx) {
  const guest = ctx.guest();
  const guestList = await ctx.capture(() => guest.collections.getFullList());

  const email = 'collections_guard@example.com';
  await createUser(pb, email);
  const { client: user } = await signInUser(ctx, email);

  const userList = await ctx.capture(() => user.collections.getFullList());
  const userCreate = await ctx.capture(() => user.collections.create({ name: 'forbidden_col', type: 'base' }));

  return {
    guestList,
    userList,
    userCreate,
    guestGetHealth: await guest.health.check(),
  };
}
