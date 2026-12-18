import { createUser, signInUser } from '../lib/helpers.mjs';

export const name = 'rules_owner_only';

export async function run(pb, ctx) {
  const usersCollection = await pb.collections.getOne('users');
  await pb.collections.create({
    name: 'rules_owner',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      {
        name: 'owner',
        type: 'relation',
        collectionId: usersCollection.id,
        maxSelect: 1,
      },
    ],
    listRule: 'owner = @request.auth.id',
    viewRule: 'owner = @request.auth.id',
    createRule: "@request.auth.id != '' && @request.body.owner = @request.auth.id",
    updateRule: 'owner = @request.auth.id',
    deleteRule: 'owner = @request.auth.id',
  });

  const aliceEmail = 'rules_owner_alice@example.com';
  const bobEmail = 'rules_owner_bob@example.com';
  const aliceRec = await createUser(pb, aliceEmail);
  const bobRec = await createUser(pb, bobEmail);
  const { client: alice } = await signInUser(ctx, aliceEmail);
  const { client: bob } = await signInUser(ctx, bobEmail);
  const guest = ctx.guest();

  const aliceSeed = await pb.collection('rules_owner').create({
    title: 'alice seeded',
    owner: aliceRec.id,
  });
  const bobSeed = await pb.collection('rules_owner').create({
    title: 'bob seeded',
    owner: bobRec.id,
  });

  const titles = (list) => list.map((r) => r.title).sort();
  const probeList = async (client) => {
    const res = await ctx.capture(() => client.collection('rules_owner').getFullList());
    return Array.isArray(res) ? { ok: true, titles: titles(res) } : res;
  };

  const guestList = await probeList(guest);
  const guestGetAlice = await ctx.capture(() =>
    guest.collection('rules_owner').getOne(aliceSeed.id),
  );
  const guestCreate = await ctx.capture(() =>
    guest.collection('rules_owner').create({ title: 'guest', owner: aliceRec.id }),
  );

  const aliceList = await probeList(alice);
  const aliceGetOwn = await ctx.capture(() =>
    alice.collection('rules_owner').getOne(aliceSeed.id),
  );
  const aliceGetBob = await ctx.capture(() =>
    alice.collection('rules_owner').getOne(bobSeed.id),
  );
  const aliceUpdateOwn = await ctx.capture(() =>
    alice.collection('rules_owner').update(aliceSeed.id, { title: 'alice updated' }),
  );
  const aliceUpdateBob = await ctx.capture(() =>
    alice.collection('rules_owner').update(bobSeed.id, { title: 'hacked' }),
  );
  const aliceDeleteBob = await ctx.capture(() =>
    alice.collection('rules_owner').delete(bobSeed.id),
  );
  const aliceCreateOwn = await ctx.capture(() =>
    alice.collection('rules_owner').create({ title: 'alice new', owner: aliceRec.id }),
  );
  const aliceCreateOther = await ctx.capture(() =>
    alice.collection('rules_owner').create({ title: 'spoof', owner: bobRec.id }),
  );

  const bobList = await probeList(bob);
  const suList = await pb.collection('rules_owner').getFullList({ sort: 'title' });
  const suUpdateBob = await ctx.capture(() =>
    pb.collection('rules_owner').update(bobSeed.id, { title: 'bob by su' }),
  );
  const suDeleteAliceNew = await ctx.capture(() =>
    pb.collection('rules_owner').delete(aliceCreateOwn.id),
  );
  return {
    guestList,
    guestGetAlice,
    guestCreate,
    aliceList,
    aliceGetOwn,
    aliceGetBob,
    aliceUpdateOwn,
    aliceUpdateBob,
    aliceDeleteBob,
    aliceCreateOwn,
    aliceCreateOther,
    bobList,
    suList,
    suUpdateBob,
    suDeleteAliceNew,
  };
}
