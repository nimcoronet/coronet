export const name = 'collections_create_auth_defaults';

export async function run(pb) {
  const created = await pb.collections.create({
    name: 'cols_auth_defaults',
    type: 'auth',
  });
  const fetched = await pb.collections.getOne('cols_auth_defaults');
  const methods = await pb.collection('cols_auth_defaults').listAuthMethods();
  return { created, fetched, methods };
}
