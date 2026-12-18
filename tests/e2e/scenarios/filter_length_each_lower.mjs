export const name = 'filter_length_each_lower';

export async function run(pb) {
  await pb.collections.create({
    name: 'flt_mods',
    type: 'base',
    fields: [
      { name: 'name', type: 'text' },
      { name: 'tags', type: 'select', values: ['Foo', 'bar', 'BAZ'], maxSelect: 3 },
    ],
  });
  await pb.collection('flt_mods').create({ name: 'Hello World', tags: ['Foo', 'bar'] });
  await pb.collection('flt_mods').create({ name: 'hello', tags: ['BAZ'] });
  await pb.collection('flt_mods').create({ name: 'MiXeD', tags: ['Foo'] });

  const filters = [
    "name:lower = 'hello world'",
    "name:lower ~ 'hello'",
    'tags:length = 2',
    "tags:each ?= 'Foo'",
    'tags:length >= 1',
    "name:lower = 'mixed'",
  ];
  const out = {};
  for (const filter of filters) {
    const list = await pb.collection('flt_mods').getFullList({ filter, sort: 'name:lower' });
    out[filter] = list.map((r) => r.name);
  }
  return out;
}
