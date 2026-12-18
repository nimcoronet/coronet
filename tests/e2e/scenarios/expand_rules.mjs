import { createUser, signInUser } from '../lib/helpers.mjs';

export const name = 'expand_rules';

export async function run(pb, ctx) {
  const target = await pb.collections.create({
    name: 'exp_rules_target',
    type: 'base',
    fields: [{ name: 'secret', type: 'text' }],
    listRule: '@request.auth.id != ""',
    viewRule: '@request.auth.id != ""',
  });
  const targetRec = await pb.collection('exp_rules_target').create({
    secret: 'private value',
  });
  await pb.collections.create({
    name: 'exp_rules_posts',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'target', type: 'relation', collectionId: target.id, maxSelect: 1 },
    ],
    listRule: '',
    viewRule: '',
  });
  await pb.collection('exp_rules_posts').create({ title: 'public row', target: targetRec.id });

  const guest = ctx.guest();
  const guestExpand = await guest.collection('exp_rules_posts').getFullList({ expand: 'target' });

  const email = 'expand_rules_user@example.com';
  await createUser(pb, email);
  const { client: user } = await signInUser(ctx, email);
  const userExpand = await user.collection('exp_rules_posts').getFullList({ expand: 'target' });
  const suExpand = await pb.collection('exp_rules_posts').getFullList({ expand: 'target' });
  return { guestExpand, userExpand, suExpand };
}
