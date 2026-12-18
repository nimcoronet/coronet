export const name = 'collections_import_validation_error';

export async function run(pb, ctx) {
  const sentinel = await pb.collections.create({
    name: 'cols_import_err_sentinel',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  const invalid = await ctx.capture(() =>
    pb.collections.import([{ name: '', type: 'base', fields: [{ name: 'a', type: 'number', min: 5, max: 1 }] }], false),
  );
  const after = await pb.collections.getOne('cols_import_err_sentinel');
  return { sentinel, invalid, after };
}
