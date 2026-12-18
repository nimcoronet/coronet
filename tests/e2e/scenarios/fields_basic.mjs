export const name = 'fields_basic';

export async function run(pb) {
  const target = await pb.collections.create({
    name: 'pick_target',
    type: 'base',
    fields: [{ name: 'name', type: 'text' }],
  });
  const t = await pb.collection('pick_target').create({ name: 'target row' });
  await pb.collections.create({
    name: 'pick_basic',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'body', type: 'text' },
      { name: 'rel', type: 'relation', collectionId: target.id, maxSelect: 1 },
    ],
  });
  await pb.collection('pick_basic').create({ title: 'first', body: 'body one', rel: t.id });
  await pb.collection('pick_basic').create({ title: 'second', body: 'body two', rel: t.id });

  const listSimple = await pb.collection('pick_basic').getList(1, 10, {
    sort: 'title',
    fields: 'id,title',
  });
  const listWildcard = await pb.collection('pick_basic').getList(1, 10, {
    sort: 'title',
    fields: '*,rel.id',
  });
  const listNested = await pb.collection('pick_basic').getList(1, 10, {
    sort: 'title',
    fields: 'title,rel.name',
  });
  const listMissing = await pb.collection('pick_basic').getList(1, 10, {
    sort: 'title',
    fields: 'id,doesnotexist',
  });
  return { listSimple, listWildcard, listNested, listMissing };
}
