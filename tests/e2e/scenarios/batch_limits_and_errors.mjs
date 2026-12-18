export const name = 'batch_limits_and_errors';

export async function run(pb, ctx) {
  const original = await pb.settings.getAll();
  await pb.settings.update({
    batch: { ...original.batch, enabled: true, maxRequests: 2 },
  });
  try {
    await pb.collections.create({
      name: 'batch_limits',
      type: 'base',
      fields: [{ name: 'title', type: 'text' }],
    });
    const tooMany = pb.createBatch();
    for (const title of ['a', 'b', 'c']) {
      tooMany.collection('batch_limits').create({ title });
    }
    const tooManyError = await ctx.capture(() => tooMany.send());

    const missingCollection = pb.createBatch();
    missingCollection.collection('batch_no_such_collection').create({ title: 'x' });
    const missingCollectionError = await ctx.capture(() => missingCollection.send());

    const badBody = await ctx.capture(() =>
      pb.send('/api/batch', { method: 'POST', body: { requests: [] } }),
    );

    const list = await pb.collection('batch_limits').getFullList({ sort: 'title' });
    return { tooManyError, missingCollectionError, badBody, list };
  } finally {
    await pb.settings.update({ batch: original.batch });
  }
}
