export const name = 'pagination_skip_total';

export async function run(pb) {
  await pb.collections.create({
    name: 'page_skip',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  for (let i = 1; i <= 5; i++) {
    await pb.collection('page_skip').create({ title: `s${i}` });
  }
  const skip = await pb.collection('page_skip').getList(1, 2, {
    sort: 'title',
    skipTotal: true,
  });
  const full = await pb.collection('page_skip').getFullList({ sort: 'title' });
  const skipPage2 = await pb.collection('page_skip').getList(2, 2, {
    sort: 'title',
    skipTotal: true,
  });
  return {
    skip: { ...skip, items: skip.items.map((r) => r.title) },
    skipPage2: { ...skipPage2, items: skipPage2.items.map((r) => r.title) },
    full: full.map((r) => r.title),
  };
}
