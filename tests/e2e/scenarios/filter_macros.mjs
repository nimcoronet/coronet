export const name = 'filter_macros';

export async function run(pb) {
  await pb.collections.create({
    name: 'flt_macros',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'n', type: 'number' },
      { name: 'created', type: 'autodate', onCreate: true },
    ],
  });
  await pb.collection('flt_macros').create({ title: 'one', n: 1 });
  await pb.collection('flt_macros').create({ title: 'two', n: 2 });

  const filters = [
    'created <= @now',
    'created < @tomorrow',
    'created > @yesterday',
    '@todayStart <= @todayEnd',
    '@year = @year',
    '@month = @month && @weekday >= 0',
    '@second >= 0 && @minute >= 0 && @hour >= 0',
    '@day >= 1',
  ];
  const out = {};
  for (const filter of filters) {
    const list = await pb.collection('flt_macros').getFullList({ filter, sort: 'title' });
    out[filter] = list.map((r) => r.title);
  }
  return out;
}
