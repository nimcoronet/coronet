export const name = 'collections_validation_duplicate_name';

export async function run(pb, ctx) {
  const created = await pb.collections.create({
    name: 'cols_dup_name',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  const duplicateExact = await ctx.capture(() =>
    pb.collections.create({ name: 'cols_dup_name', type: 'base' }),
  );
  const duplicateCase = await ctx.capture(() =>
    pb.collections.create({ name: 'COLS_DUP_NAME', type: 'base' }),
  );
  const duplicateIdLookup = await ctx.capture(() =>
    pb.collections.create({ name: created.id, type: 'base' }),
  );
  return { created, duplicateExact, duplicateCase, duplicateIdLookup };
}
