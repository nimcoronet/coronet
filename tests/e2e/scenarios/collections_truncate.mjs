export const name = 'collections_truncate';

export async function run(pb) {
  const created = await pb.collections.create({
    name: 'cols_truncate',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  const records = [];
  for (const title of ['one', 'two', 'three']) {
    records.push(await pb.collection('cols_truncate').create({ title }));
  }
  const before = await pb.collection('cols_truncate').getList(1, 10, { sort: 'title' });
  const truncated = await pb.collections.truncate(created.id);
  const after = await pb.collection('cols_truncate').getList(1, 10);
  const truncatedAgain = await pb.collections.truncate('cols_truncate');
  return { created, records, before, truncated, after, truncatedAgain };
}
