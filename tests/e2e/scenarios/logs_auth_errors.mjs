import { createUser, signInUser } from '../lib/helpers.mjs';

export const name = 'logs_auth_errors';

export async function run(pb, ctx) {
  const email = 'logs_guard@example.com';
  await createUser(pb, email);
  const { client: user } = await signInUser(ctx, email);
  const guest = ctx.guest();
  const missing = await ctx.capture(() => pb.logs.getOne('missing12345678'));
  const badFilter = await ctx.capture(() =>
    pb.logs.getList(1, 5, { filter: 'invalid = ' }),
  );
  const statsBadFilter = await ctx.capture(() =>
    pb.logs.getStats({ filter: 'invalid = ' }),
  );
  return {
    guestList: await ctx.capture(() => guest.logs.getList()),
    userList: await ctx.capture(() => user.logs.getList()),
    missing,
    badFilter,
    statsBadFilter,
  };
}
