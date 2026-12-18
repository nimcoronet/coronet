export const name = 'sort_random_excluded';

export async function run(pb) {
  await pb.collections.create({
    name: 'sort_random',
    type: 'base',
    fields: [{ name: 'name', type: 'text' }],
  });
  for (const name of ['a', 'b', 'c', 'd', 'e']) {
    await pb.collection('sort_random').create({ name });
  }
  const first = await pb.collection('sort_random').getFullList({ sort: '@random' });
  const second = await pb.collection('sort_random').getFullList({ sort: '@random' });
  // @random ordering is intentionally excluded from the differential comparison.
  return {
    count: first.length,
    sortedNames: first.map((r) => r.name).sort(),
    uniqueNames: new Set(first.map((r) => r.name)).size,
    secondCount: second.length,
    secondSortedNames: second.map((r) => r.name).sort(),
  };
}
