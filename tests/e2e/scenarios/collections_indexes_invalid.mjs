export const name = 'collections_indexes_invalid';

export async function run(pb, ctx) {
  const invalidExpression = await ctx.capture(() =>
    pb.collections.create({
      name: 'cols_idx_bad_expr',
      type: 'base',
      fields: [{ name: 'title', type: 'text' }],
      indexes: ['CREATE INDEX'],
    }),
  );
  const duplicateName = await ctx.capture(() =>
    pb.collections.create({
      name: 'cols_idx_bad_dupname',
      type: 'base',
      fields: [{ name: 'title', type: 'text' }],
      indexes: [
        'CREATE INDEX `idx_same_name` ON `cols_idx_bad_dupname` (`title`)',
        'CREATE INDEX `IDX_SAME_NAME` ON `cols_idx_bad_dupname` (`title`)',
      ],
    }),
  );
  const duplicateDefinition = await ctx.capture(() =>
    pb.collections.create({
      name: 'cols_idx_bad_dupdef',
      type: 'base',
      fields: [{ name: 'title', type: 'text' }],
      indexes: [
        'CREATE INDEX `idx_cols_idx_def_1` ON `cols_idx_bad_dupdef` (`title`)',
        'CREATE INDEX `idx_cols_idx_def_2` ON `cols_idx_bad_dupdef` (`title`)',
      ],
    }),
  );
  return { invalidExpression, duplicateName, duplicateDefinition };
}
