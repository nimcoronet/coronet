export const name = 'collections_import';

export async function run(pb, ctx) {
  const imported = await pb.collections.import(
    [
      {
        name: 'cols_import_a',
        type: 'base',
        fields: [{ name: 'title', type: 'text' }],
      },
      {
        name: 'cols_import_auth',
        type: 'auth',
      },
    ],
    false,
  );
  const collA = await pb.collections.getOne('cols_import_a');
  const authA = await pb.collections.getOne('cols_import_auth');
  const rec = await pb.collection('cols_import_a').create({ title: 'imported record' });
  return { imported, collA, authA, rec };
}
