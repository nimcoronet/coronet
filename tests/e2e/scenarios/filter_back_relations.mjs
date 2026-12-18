export const name = 'filter_back_relations';

export async function run(pb) {
  const authors = await pb.collections.create({
    name: 'flt_back_authors',
    type: 'base',
    fields: [{ name: 'name', type: 'text' }],
  });
  const alice = await pb.collection('flt_back_authors').create({ name: 'Alice' });
  const bob = await pb.collection('flt_back_authors').create({ name: 'Bob' });

  await pb.collections.create({
    name: 'flt_back_posts',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      {
        name: 'author',
        type: 'relation',
        collectionId: authors.id,
        maxSelect: 1,
      },
    ],
  });
  await pb.collection('flt_back_posts').create({ title: 'A1', author: alice.id });
  await pb.collection('flt_back_posts').create({ title: 'A2', author: alice.id });
  await pb.collection('flt_back_posts').create({ title: 'B1', author: bob.id });

  const filters = [
    "flt_back_posts_via_author.title ?= 'A1'",
    "flt_back_posts_via_author.title = 'A1'",
    "flt_back_posts_via_author.title ~ 'B'",
    "flt_back_posts_via_author.title ?~ 'A'",
  ];
  const out = {};
  for (const filter of filters) {
    const list = await pb.collection('flt_back_authors').getFullList({ filter, sort: 'name' });
    out[filter] = list.map((r) => r.name);
  }
  return out;
}
