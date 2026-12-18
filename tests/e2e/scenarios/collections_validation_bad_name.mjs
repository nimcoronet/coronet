export const name = 'collections_validation_bad_name';

export async function run(pb, ctx) {
  const badName = await ctx.capture(() =>
    pb.collections.create({ name: 'Bad Name!', type: 'base' }),
  );
  const emptyName = await ctx.capture(() => pb.collections.create({ type: 'base' }));
  const viaName = await ctx.capture(() =>
    pb.collections.create({ name: 'bad_via_name', type: 'base' }),
  );
  const reservedTable = await ctx.capture(() =>
    pb.collections.create({ name: 'sqlite_sequence', type: 'base' }),
  );
  return { badName, emptyName, viaName, reservedTable };
}
