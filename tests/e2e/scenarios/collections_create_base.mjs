export const name = 'collections_create_base';

export async function run(pb) {
  const created = await pb.collections.create({
    name: 'cols_create_base',
    type: 'base',
    fields: [{ name: 'title', type: 'text', required: true, max: 80 }],
    listRule: '',
    viewRule: '@request.auth.id != ""',
  });
  const fetched = await pb.collections.getOne('cols_create_base');
  const fetchedById = await pb.collections.getOne(created.id);
  return { created, fetched, fetchedById };
}
