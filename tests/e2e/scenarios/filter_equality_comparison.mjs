export const name = 'filter_equality_comparison';

export async function run(pb) {
  await pb.collections.create({
    name: 'flt_equality',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'n', type: 'number' },
      { name: 'flag', type: 'bool' },
      { name: 'dt', type: 'date' },
    ],
  });
  const rows = [
    { title: 'alpha', n: 1, flag: true, dt: '2024-01-01 00:00:00.000Z' },
    { title: 'beta', n: 2, flag: false, dt: '2024-02-01 00:00:00.000Z' },
    { title: 'Alpha', n: 3, flag: true, dt: '2024-03-01 00:00:00.000Z' },
  ];
  for (const row of rows) await pb.collection('flt_equality').create(row);

  const filters = [
    "title = 'alpha'",
    "title != 'alpha'",
    'n < 3',
    'n <= 2',
    'n > 1',
    'n >= 2',
    'flag = true',
    'flag = false',
    "dt >= '2024-02-01 00:00:00.000Z'",
    "title = 'Alpha'",
  ];
  const out = {};
  for (const filter of filters) {
    const list = await pb.collection('flt_equality').getFullList({ filter, sort: 'title' });
    out[filter] = list.map((r) => r.title);
  }
  return out;
}
