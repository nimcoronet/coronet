export const name = 'records_view_write_error';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'rec_viewsrc',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  const rec = await pb.collection('rec_viewsrc').create({ title: 'source row' });
  await pb.collections.create({
    name: 'rec_viewout',
    type: 'view',
    viewQuery: 'select id, title from rec_viewsrc',
  });
  const list = await pb.collection('rec_viewout').getList();
  const create = await ctx.capture(() =>
    pb.collection('rec_viewout').create({ title: 'nope' }),
  );
  const update = await ctx.capture(() =>
    pb.collection('rec_viewout').update(rec.id, { title: 'nope' }),
  );
  const del = await ctx.capture(() => pb.collection('rec_viewout').delete(rec.id));
  return { rec, list, create, update, del };
}
