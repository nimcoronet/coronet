export const name = 'sort_basic';

export async function run(pb) {
  await pb.collections.create({
    name: 'sort_basic',
    type: 'base',
    fields: [
      { name: 'name', type: 'text' },
      { name: 'n', type: 'number' },
      { name: 'created', type: 'autodate', onCreate: true },
    ],
  });
  const rows = [
    { name: 'b', n: 2 },
    { name: 'a', n: 3 },
    { name: 'c', n: 1 },
    { name: 'd', n: 2 },
  ];
  for (const row of rows) await pb.collection('sort_basic').create(row);

  const names = async (sort) =>
    (await pb.collection('sort_basic').getFullList({ sort })).map((r) => r.name);
  const newestRecords = (
    await pb.collection('sort_basic').getFullList({ sort: '-created' })
  ).map((r) => ({ name: r.name, created: r.created }));

  return {
    asc: await names('name'),
    desc: await names('-name'),
    nThenName: await names('n,name'),
    negNThenName: await names('-n,name'),
    created: await names('created'),
    negCreated: await names('-created'),
    newestRecords,
  };
}
