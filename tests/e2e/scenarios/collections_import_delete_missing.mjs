export const name = 'collections_import_delete_missing';

export async function run(pb, ctx) {
  const extra = await pb.collections.create({
    name: 'cols_import_extra',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  const existing = await pb.collections.getFullList({ filter: 'system = false' });
  const kept = existing
    .filter((c) => c.id !== extra.id && c.name !== 'cols_import_extra')
    .map((c) => JSON.parse(JSON.stringify(c)));

  const keepNames = new Set(kept.map((c) => c.name));
  if (!keepNames.has('cols_import_keep')) {
    kept.push({
      name: 'cols_import_keep',
      type: 'base',
      fields: [{ name: 'title', type: 'text' }],
    });
  }

  const imported = await pb.collections.import(kept, true);
  const extraLookup = await ctx.capture(() => pb.collections.getOne('cols_import_extra'));
  const keepLookup = await pb.collections.getOne('cols_import_keep');
  const usersLookup = await pb.collections.getOne('users');
  return { imported, extraLookup, keepLookup, usersLookup };
}
