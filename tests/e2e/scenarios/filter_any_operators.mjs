export const name = 'filter_any_operators';

export async function run(pb) {
  const target = await pb.collections.create({
    name: 'flt_any_target',
    type: 'base',
    fields: [{ name: 'label', type: 'text' }],
  });
  const t1 = await pb.collection('flt_any_target').create({ label: 't1' });
  const t2 = await pb.collection('flt_any_target').create({ label: 't2' });

  await pb.collections.create({
    name: 'flt_any',
    type: 'base',
    fields: [
      { name: 'name', type: 'text' },
      { name: 'tags', type: 'select', values: ['a', 'b', 'c'], maxSelect: 3 },
      {
        name: 'rels',
        type: 'relation',
        collectionId: target.id,
        maxSelect: 3,
      },
    ],
  });
  await pb.collection('flt_any').create({ name: 'r1', tags: ['a', 'b'], rels: [t1.id, t2.id] });
  await pb.collection('flt_any').create({ name: 'r2', tags: ['b', 'c'], rels: [t2.id] });
  await pb.collection('flt_any').create({ name: 'r3', tags: ['c'], rels: [t1.id] });

  const filters = [
    "tags = 'a'",
    "tags ?= 'a'",
    "tags ?= 'c'",
    "tags ?!= 'a'",
    "tags ?~ 'b'",
    "tags ?!~ 'b'",
    "tags ?= 'a' && tags ?= 'b'",
  ];
  const out = {};
  for (const filter of filters) {
    const list = await pb.collection('flt_any').getFullList({ filter, sort: 'name' });
    out[filter] = list.map((r) => r.name);
  }
  for (const [label, id] of [
    ['t1', t1.id],
    ['t2', t2.id],
  ]) {
    const list = await pb.collection('flt_any').getFullList({
      filter: pb.filter('rels ?= {:id}', { id }),
      sort: 'name',
    });
    out[`rels ?= ${label}`] = list.map((r) => r.name);
  }
  return out;
}
