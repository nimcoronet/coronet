export const name = 'collections_list_pagination';

export async function run(pb) {
  const names = ['cols_list_a', 'cols_list_b', 'cols_list_c', 'cols_list_d', 'cols_list_e'];
  for (const name of names) {
    await pb.collections.create({
      name,
      type: 'base',
      fields: [{ name: 'title', type: 'text' }],
    });
  }
  const filter = "name ~ 'cols_list_'";
  const page1 = await pb.collections.getList(1, 2, { filter, sort: 'name' });
  const page2 = await pb.collections.getList(2, 2, { filter, sort: 'name' });
  const page3 = await pb.collections.getList(3, 2, { filter, sort: 'name' });
  const skipTotal = await pb.collections.getList(1, 2, { filter, sort: 'name', skipTotal: true });
  const newestFirst = await pb.collections.getList(1, 10, { filter, sort: '-created' });
  return {
    page1,
    page2,
    page3,
    skipTotal,
    newestNames: newestFirst.items.map((c) => c.name),
  };
}
