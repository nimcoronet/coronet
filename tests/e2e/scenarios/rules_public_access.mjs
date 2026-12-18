export const name = 'rules_public_access';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'rules_public',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
    listRule: '',
    viewRule: '',
    createRule: '',
    updateRule: '',
    deleteRule: '',
  });
  const guest = ctx.guest();
  const empty = await guest.collection('rules_public').getList();
  const created = await guest.collection('rules_public').create({ title: 'guest made' });
  const fetched = await guest.collection('rules_public').getOne(created.id);
  const updated = await guest.collection('rules_public').update(created.id, {
    title: 'guest updated',
  });
  const list = await guest.collection('rules_public').getList();
  const deleted = await guest.collection('rules_public').delete(created.id);
  const afterDelete = await ctx.capture(() =>
    guest.collection('rules_public').getOne(created.id),
  );
  return { empty, created, fetched, updated, list, deleted, afterDelete };
}
