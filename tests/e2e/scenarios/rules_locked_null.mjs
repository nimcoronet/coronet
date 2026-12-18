import { createUser, signInUser } from '../lib/helpers.mjs';

export const name = 'rules_locked_null';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'rules_locked',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  const seeded = await pb.collection('rules_locked').create({ title: 'seeded' });

  const email = 'rules_locked_user@example.com';
  await createUser(pb, email);
  const { client: user } = await signInUser(ctx, email);
  const guest = ctx.guest();

  const probe = async (client) => ({
    list: await ctx.capture(() => client.collection('rules_locked').getFullList()),
    get: await ctx.capture(() => client.collection('rules_locked').getOne(seeded.id)),
    create: await ctx.capture(() => client.collection('rules_locked').create({ title: 'x' })),
    update: await ctx.capture(() =>
      client.collection('rules_locked').update(seeded.id, { title: 'y' }),
    ),
    delete: await ctx.capture(() => client.collection('rules_locked').delete(seeded.id)),
  });

  const guestProbe = await probe(guest);
  const userProbe = await probe(user);

  const suList = await pb.collection('rules_locked').getFullList();
  const suGet = await pb.collection('rules_locked').getOne(seeded.id);
  const suCreate = await pb.collection('rules_locked').create({ title: 'by superuser' });
  const suUpdate = await pb.collection('rules_locked').update(seeded.id, { title: 'su updated' });
  const suDelete = await pb.collection('rules_locked').delete(suCreate.id);
  return { seeded, guestProbe, userProbe, suList, suGet, suCreate, suUpdate, suDelete };
}
