export const name = 'expand_direct';

export async function run(pb) {
  const author = await pb.collections.create({
    name: 'exp_author',
    type: 'base',
    fields: [{ name: 'name', type: 'text' }],
  });
  const alice = await pb.collection('exp_author').create({ name: 'Alice' });
  await pb.collections.create({
    name: 'exp_posts',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'author', type: 'relation', collectionId: author.id, maxSelect: 1 },
    ],
  });
  await pb.collection('exp_posts').create({ title: 'one', author: alice.id });
  await pb.collection('exp_posts').create({ title: 'two', author: alice.id });

  const list = await pb.collection('exp_posts').getList(1, 10, {
    sort: 'title',
    expand: 'author',
  });
  const one = await pb.collection('exp_posts').getFirstListItem("title = 'one'", {
    expand: 'author',
  });
  return { list, one };
}
