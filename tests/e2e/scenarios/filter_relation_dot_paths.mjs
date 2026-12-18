export const name = 'filter_relation_dot_paths';

export async function run(pb) {
  const org = await pb.collections.create({
    name: 'flt_rel_org',
    type: 'base',
    fields: [{ name: 'name', type: 'text' }],
  });
  const orgAcme = await pb.collection('flt_rel_org').create({ name: 'Acme' });
  const orgBeta = await pb.collection('flt_rel_org').create({ name: 'Beta' });

  const owner = await pb.collections.create({
    name: 'flt_rel_owner',
    type: 'base',
    fields: [
      { name: 'name', type: 'text' },
      { name: 'city', type: 'text' },
      { name: 'org', type: 'relation', collectionId: org.id, maxSelect: 1 },
    ],
  });
  const alice = await pb.collection('flt_rel_owner').create({
    name: 'Alice',
    city: 'Paris',
    org: orgAcme.id,
  });
  const bob = await pb.collection('flt_rel_owner').create({
    name: 'Bob',
    city: 'Berlin',
    org: orgBeta.id,
  });

  await pb.collections.create({
    name: 'flt_rel_post',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'owner', type: 'relation', collectionId: owner.id, maxSelect: 1 },
    ],
  });
  await pb.collection('flt_rel_post').create({ title: 'post one', owner: alice.id });
  await pb.collection('flt_rel_post').create({ title: 'post two', owner: bob.id });

  const filters = [
    "owner.name = 'Alice'",
    "owner.city = 'Berlin'",
    "owner.name != 'Alice'",
    "owner.org.name = 'Acme'",
    "owner.org.name != 'Acme'",
  ];
  const out = {};
  for (const filter of filters) {
    const list = await pb.collection('flt_rel_post').getFullList({ filter, sort: 'title' });
    out[filter] = list.map((r) => r.title);
  }
  return out;
}
