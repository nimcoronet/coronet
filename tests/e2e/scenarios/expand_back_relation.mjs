export const name = 'expand_back_relation';

export async function run(pb) {
  const authors = await pb.collections.create({
    name: 'exp_back_authors',
    type: 'base',
    fields: [{ name: 'name', type: 'text' }],
  });
  const alice = await pb.collection('exp_back_authors').create({ name: 'Alice' });
  const bob = await pb.collection('exp_back_authors').create({ name: 'Bob' });
  await pb.collections.create({
    name: 'exp_back_posts',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'author', type: 'relation', collectionId: authors.id, maxSelect: 1 },
    ],
  });
  await pb.collection('exp_back_posts').create({ title: 'A1', author: alice.id });
  await pb.collection('exp_back_posts').create({ title: 'A2', author: alice.id });
  await pb.collection('exp_back_posts').create({ title: 'B1', author: bob.id });

  const expanded = await pb.collection('exp_back_authors').getFullList({
    sort: 'name',
    expand: 'exp_back_posts_via_author',
  });
  return { expanded };
}
