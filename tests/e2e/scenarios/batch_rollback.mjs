export const name = 'batch_rollback';

export async function run(pb, ctx) {
  const original = await pb.settings.getAll();
  await pb.settings.update({ batch: { ...original.batch, enabled: true } });
  try {
    await pb.collections.create({
      name: 'batch_rollback',
      type: 'base',
      fields: [
        { name: 'title', type: 'text', required: true, min: 2 },
        { name: 'n', type: 'number' },
      ],
    });
    const seed = await pb.collection('batch_rollback').create({ title: 'ok seed', n: 1 });

    const batch = pb.createBatch();
    batch.collection('batch_rollback').create({ title: 'valid create', n: 2 });
    batch.collection('batch_rollback').create({ title: 'x', n: 3 });
    batch.collection('batch_rollback').update(seed.id, { n: 99 });
    const error = await ctx.capture(() => batch.send());
    const list = await pb.collection('batch_rollback').getFullList({ sort: 'title' });
    return { error, list };
  } finally {
    await pb.settings.update({ batch: original.batch });
  }
}
