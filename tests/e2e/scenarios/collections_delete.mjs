export const name = 'collections_delete';

export async function run(pb, ctx) {
  const created = await pb.collections.create({
    name: 'cols_delete',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  const rec = await pb.collection('cols_delete').create({ title: 'to delete' });
  const deleted = await pb.collections.delete(created.id);
  const getCollection = await ctx.capture(() => pb.collections.getOne('cols_delete'));
  const getRecord = await ctx.capture(() => pb.collection('cols_delete').getOne(rec.id));
  return { created, rec, deleted, getCollection, getRecord };
}
