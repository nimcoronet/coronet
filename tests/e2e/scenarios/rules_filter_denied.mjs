import { createUser, signInUser } from '../lib/helpers.mjs';

export const name = 'rules_filter_denied';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'rules_filter_denied',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
    listRule: '',
  });
  await pb.collection('rules_filter_denied').create({ title: 'row one' });

  const email = 'rules_filter_user@example.com';
  await createUser(pb, email);
  const { client: user } = await signInUser(ctx, email);

  const requestFilter = await ctx.capture(() =>
    user.collection('rules_filter_denied').getList(1, 10, {
      filter: "@request.auth.id != ''",
    }),
  );
  const collectionFilter = await ctx.capture(() =>
    user.collection('rules_filter_denied').getList(1, 10, {
      filter: "@collection.users.id != ''",
    }),
  );
  const superuserRequestFilter = await pb.collection('rules_filter_denied').getList(1, 10, {
    filter: "@request.auth.email = 'admin@example.com'",
  });
  const superuserCollectionFilter = await pb.collection('rules_filter_denied').getList(1, 10, {
    filter: "@collection.users.email = 'admin@example.com'",
  });
  return {
    requestFilter,
    collectionFilter,
    superuserRequestFilter,
    superuserCollectionFilter,
  };
}
