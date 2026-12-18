export const name = 'batch_crud';

export async function run(pb) {
  const original = await pb.settings.getAll();
  await pb.settings.update({ batch: { ...original.batch, enabled: true } });
  try {
    await pb.collections.create({
      name: 'batch_crud',
      type: 'base',
      fields: [
        { name: 'title', type: 'text' },
        { name: 'n', type: 'number' },
      ],
    });
    const seedUpdate = await pb.collection('batch_crud').create({ title: 'seed update', n: 1 });
    const seedDelete = await pb.collection('batch_crud').create({ title: 'seed delete', n: 2 });

    const batch = pb.createBatch();
    batch.collection('batch_crud').create({ title: 'created in batch', n: 10 });
    batch.collection('batch_crud').upsert({ id: 'fixedbatch12345', title: 'upserted', n: 20 });
    batch.collection('batch_crud').update(seedUpdate.id, { n: 3 });
    batch.collection('batch_crud').delete(seedDelete.id);
    const results = await batch.send();

    const list = await pb.collection('batch_crud').getFullList({ sort: 'title' });
    return { results, list };
  } finally {
    await pb.settings.update({ batch: original.batch });
  }
}
