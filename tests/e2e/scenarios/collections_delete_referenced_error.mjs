export const name = 'collections_delete_referenced_error';

export async function run(pb, ctx) {
  const target = await pb.collections.create({
    name: 'cols_ref_target',
    type: 'base',
    fields: [{ name: 'label', type: 'text' }],
  });
  const child = await pb.collections.create({
    name: 'cols_ref_child',
    type: 'base',
    fields: [
      { name: 'parent', type: 'relation', collectionId: target.id, maxSelect: 1 },
    ],
  });
  const deleteError = await ctx.capture(() => pb.collections.delete(target.id));
  return { target, child, deleteError };
}
