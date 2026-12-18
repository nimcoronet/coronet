export const name = 'filter_null_empty';

export async function run(pb) {
  await pb.collections.create({
    name: 'flt_null',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 't', type: 'text' },
      { name: 'n', type: 'number' },
      { name: 'flag', type: 'bool' },
    ],
  });
  await pb.collection('flt_null').create({ title: 'r1', t: '', n: 0, flag: false });
  await pb.collection('flt_null').create({ title: 'r2', t: 'x', n: 1, flag: true });
  await pb.collection('flt_null').create({ title: 'r3', t: '', n: 2, flag: false });

  const filters = [
    "t = ''",
    "t != ''",
    't = null',
    "t != null",
    'n = 0',
    'flag = false',
    'flag = true',
    '(n = 0 || n = 2) && flag = false',
    "t ~ 'x' || n = 2",
  ];
  const out = {};
  for (const filter of filters) {
    const list = await pb.collection('flt_null').getFullList({ filter, sort: 'title' });
    out[filter] = list.map((r) => r.title);
  }
  return out;
}
