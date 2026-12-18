import { createUser, signInUser } from '../lib/helpers.mjs';

export const name = 'rules_owner_update_fields';

export async function run(pb, ctx) {
  const usersCollection = await pb.collections.getOne('users');
  await pb.collections.create({
    name: 'rules_owner_fields',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'note', type: 'text' },
      { name: 'owner', type: 'relation', collectionId: usersCollection.id, maxSelect: 1 },
    ],
    listRule: 'owner = @request.auth.id',
    viewRule: 'owner = @request.auth.id',
    createRule: "@request.auth.id != ''",
    updateRule: 'owner = @request.auth.id && title != "locked"',
    deleteRule: 'owner = @request.auth.id',
  });

  const email = 'rules_owner_fields@example.com';
  const userRec = await createUser(pb, email);
  const { client: user } = await signInUser(ctx, email);
  const row = await pb.collection('rules_owner_fields').create({
    title: 'editable',
    note: 'note one',
    owner: userRec.id,
  });

  const updateOk = await ctx.capture(() =>
    user.collection('rules_owner_fields').update(row.id, { note: 'note two' }),
  );
  const updateBlocked = await ctx.capture(() =>
    user.collection('rules_owner_fields').update(row.id, { title: 'locked' }),
  );
  const after = await pb.collection('rules_owner_fields').getOne(row.id);
  const createForOther = await ctx.capture(() =>
    user.collection('rules_owner_fields').create({
      title: 'other owner',
      owner: 'someoneelse123',
    }),
  );
  return { row, updateOk, updateBlocked, after, createForOther };
}
