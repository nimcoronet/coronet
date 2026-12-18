export const name = 'collections_create_view';

export async function run(pb) {
  const source = await pb.collections.create({
    name: 'cols_view_src',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'n', type: 'number' },
      { name: 'flag', type: 'bool' },
    ],
  });
  await pb.collection('cols_view_src').create({ title: 'alpha', n: 1, flag: true });
  await pb.collection('cols_view_src').create({ title: 'beta', n: 2, flag: false });

  const view = await pb.collections.create({
    name: 'cols_view_out',
    type: 'view',
    viewQuery: 'select id, title, n, flag from cols_view_src',
  });
  const fetched = await pb.collections.getOne('cols_view_out');
  const list = await pb.collection('cols_view_out').getList(1, 10, { sort: 'n' });
  return { source, view, fetched, list };
}
