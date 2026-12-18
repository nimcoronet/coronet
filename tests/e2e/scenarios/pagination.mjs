export const name = 'pagination';

export async function run(pb) {
  await pb.collections.create({
    name: 'page_basic',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  for (let i = 1; i <= 5; i++) {
    await pb.collection('page_basic').create({ title: `p${i}` });
  }
  const page1 = await pb.collection('page_basic').getList(1, 2, { sort: 'title' });
  const page2 = await pb.collection('page_basic').getList(2, 2, { sort: 'title' });
  const page3 = await pb.collection('page_basic').getList(3, 2, { sort: 'title' });
  const pageBeyond = await pb.collection('page_basic').getList(99, 2, { sort: 'title' });
  const defaults = await pb.collection('page_basic').getList();
  return {
    page1: { ...page1, items: page1.items.map((r) => r.title) },
    page2: { ...page2, items: page2.items.map((r) => r.title) },
    page3: { ...page3, items: page3.items.map((r) => r.title) },
    pageBeyond: { ...pageBeyond, items: pageBeyond.items.map((r) => r.title) },
    defaults: { ...defaults, items: defaults.items.map((r) => r.title) },
  };
}
