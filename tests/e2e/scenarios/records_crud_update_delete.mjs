export const name = 'records_crud_update_delete';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'rec_crud',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'n', type: 'number' },
    ],
  });
  const created = await pb.collection('rec_crud').create({ title: 'first', n: 1 });
  const fetched = await pb.collection('rec_crud').getOne(created.id);
  const updated = await pb.collection('rec_crud').update(created.id, {
    title: 'second',
    n: 2,
  });
  const list = await pb.collection('rec_crud').getList(1, 10);
  const deleted = await pb.collection('rec_crud').delete(created.id);
  const afterDelete = await ctx.capture(() => pb.collection('rec_crud').getOne(created.id));
  const emptyList = await pb.collection('rec_crud').getList(1, 10);
  return { created, fetched, updated, list, deleted, afterDelete, emptyList };
}
