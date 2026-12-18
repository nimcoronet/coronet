export const name = 'sort_relation';

export async function run(pb, ctx) {
  const org = await pb.collections.create({
    name: 'sort_rel_org',
    type: 'base',
    fields: [{ name: 'name', type: 'text' }],
  });
  const zed = await pb.collection('sort_rel_org').create({ name: 'Zed' });
  const alpha = await pb.collection('sort_rel_org').create({ name: 'Alpha' });
  const mid = await pb.collection('sort_rel_org').create({ name: 'Mid' });

  await pb.collections.create({
    name: 'sort_rel_item',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'org', type: 'relation', collectionId: org.id, maxSelect: 1 },
    ],
  });
  await pb.collection('sort_rel_item').create({ title: 'item z', org: zed.id });
  await pb.collection('sort_rel_item').create({ title: 'item a', org: alpha.id });
  await pb.collection('sort_rel_item').create({ title: 'item m', org: mid.id });

  const byOrg = await ctx.capture(async () => {
    const list = await pb.collection('sort_rel_item').getFullList({ sort: 'org.name' });
    return list.map((r) => r.title);
  });
  const byOrgDesc = await ctx.capture(async () => {
    const list = await pb.collection('sort_rel_item').getFullList({ sort: '-org.name' });
    return list.map((r) => r.title);
  });
  return { byOrg, byOrgDesc };
}
