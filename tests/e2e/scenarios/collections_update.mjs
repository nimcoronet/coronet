export const name = 'collections_update';

export async function run(pb) {
  const created = await pb.collections.create({
    name: 'cols_update',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  const rec = await pb.collection('cols_update').create({ title: 'before rename' });

  const fields = [
    ...created.fields,
    { name: 'n', type: 'number', min: 0, max: 10 },
  ];
  const updated = await pb.collections.update(created.id, {
    name: 'cols_update_renamed',
    fields,
    listRule: '',
    viewRule: '',
    createRule: '',
    updateRule: '',
    deleteRule: '',
  });
  const fetched = await pb.collections.getOne('cols_update_renamed');
  const oldLookup = await ctxCaptureErr(() => pb.collections.getOne('cols_update'));
  const recAfter = await pb.collection('cols_update_renamed').getOne(rec.id);
  return { created, rec, updated, fetched, oldLookup, recAfter };

  async function ctxCaptureErr(fn) {
    try {
      return await fn();
    } catch (e) {
      return { status: e.status, response: e.response };
    }
  }
}
