export const name = 'filter_like_operators';

export async function run(pb) {
  await pb.collections.create({
    name: 'flt_like',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'code', type: 'text' },
    ],
  });
  const rows = [
    { title: 'Hello World', code: 'abc' },
    { title: 'goodbye world', code: 'ABC' },
    { title: '100% real', code: 'a_b' },
    { title: 'a_b c', code: 'x-y' },
    { title: 'x(y) z', code: 'plain' },
  ];
  for (const row of rows) await pb.collection('flt_like').create(row);

  const filters = [
    "title ~ 'hello'",
    "title !~ 'world'",
    "title ~ 'world'",
    "title !~ 'hello'",
    "title ~ '100%'",
    "title ~ 'a_b'",
    "title ~ 'x(y)'",
    "code ~ 'abc'",
  ];
  const out = {};
  for (const filter of filters) {
    const list = await pb.collection('flt_like').getFullList({ filter, sort: 'title' });
    out[filter] = list.map((r) => r.title);
  }
  return out;
}
