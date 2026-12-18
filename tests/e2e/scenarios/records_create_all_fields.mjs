export const name = 'records_create_all_fields';

export async function run(pb) {
  const target = await pb.collections.create({
    name: 'rec_types_target',
    type: 'base',
    fields: [{ name: 'label', type: 'text' }],
  });
  const targetRecord = await pb.collection('rec_types_target').create({ label: 'target one' });

  await pb.collections.create({
    name: 'rec_types_all',
    type: 'base',
    fields: [
      { name: 'title', type: 'text', required: true },
      { name: 'n', type: 'number' },
      { name: 'flag', type: 'bool' },
      { name: 'email', type: 'email' },
      { name: 'url', type: 'url' },
      { name: 'body', type: 'editor' },
      { name: 'due', type: 'date' },
      { name: 'choice', type: 'select', values: ['a', 'b', 'c'], maxSelect: 1 },
      { name: 'tags', type: 'select', values: ['a', 'b', 'c'], maxSelect: 3 },
      { name: 'meta', type: 'json' },
      { name: 'parent', type: 'relation', collectionId: target.id, maxSelect: 1 },
      { name: 'parents', type: 'relation', collectionId: target.id, maxSelect: 3 },
      { name: 'loc', type: 'geoPoint' },
      { name: 'created_at', type: 'autodate', onCreate: true },
      { name: 'updated_at', type: 'autodate', onCreate: true, onUpdate: true },
    ],
  });

  const record = await pb.collection('rec_types_all').create({
    title: 'Hello',
    n: 3.5,
    flag: true,
    email: 'test@example.com',
    url: 'https://example.com/page',
    body: '<p>Hello</p>',
    due: '2024-01-02T03:04:05Z',
    choice: 'b',
    tags: ['c', 'a', 'c'],
    meta: { a: 1, arr: [true, null, 'x'] },
    parent: targetRecord.id,
    parents: [targetRecord.id],
    loc: { lon: 12.5, lat: -34.25 },
  });
  const fetched = await pb.collection('rec_types_all').getOne(record.id);
  return { targetRecord, record, fetched };
}
