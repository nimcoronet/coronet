export const name = 'filter_multimatch_each';

export async function run(pb) {
  await pb.collections.create({
    name: 'flt_multi',
    type: 'base',
    fields: [
      { name: 'name', type: 'text' },
      { name: 'tags', type: 'select', values: ['a', 'b', 'c', 'd'], maxSelect: 3 },
    ],
  });
  await pb.collection('flt_multi').create({ name: 'r1', tags: ['a', 'b'] });
  await pb.collection('flt_multi').create({ name: 'r2', tags: ['b', 'c'] });
  await pb.collection('flt_multi').create({ name: 'r3', tags: ['a', 'c'] });

  const filters = [
    'tags:length = 2',
    'tags:length > 1',
    "tags:each = 'a'",
    "tags:each ?= 'a'",
    "tags ?= 'a'",
    "tags = 'a'",
    "tags != 'a'",
    "tags:each ~ 'b'",
  ];
  const out = {};
  for (const filter of filters) {
    const list = await pb.collection('flt_multi').getFullList({ filter, sort: 'name' });
    out[filter] = list.map((r) => r.name);
  }
  return out;
}
