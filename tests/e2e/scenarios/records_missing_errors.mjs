export const name = 'records_missing_errors';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'rec_missing',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  const getMissingRecord = await ctx.capture(() =>
    pb.collection('rec_missing').getOne('missing12345678'),
  );
  const updateMissingRecord = await ctx.capture(() =>
    pb.collection('rec_missing').update('missing12345678', { title: 'x' }),
  );
  const deleteMissingRecord = await ctx.capture(() =>
    pb.collection('rec_missing').delete('missing12345678'),
  );
  const listMissingCollection = await ctx.capture(() =>
    pb.collection('rec_no_such_collection').getList(),
  );
  const createMissingCollection = await ctx.capture(() =>
    pb.collection('rec_no_such_collection').create({ title: 'x' }),
  );
  return {
    getMissingRecord,
    updateMissingRecord,
    deleteMissingRecord,
    listMissingCollection,
    createMissingCollection,
  };
}
