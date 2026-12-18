export const name = 'collections_indexes';

export async function run(pb, ctx) {
  const created = await pb.collections.create({
    name: 'cols_indexes',
    type: 'base',
    fields: [
      { name: 'email', type: 'text' },
      { name: 'name', type: 'text' },
    ],
    indexes: [
      'CREATE UNIQUE INDEX `idx_cols_indexes_email` ON `cols_indexes` (`email`)',
      "CREATE INDEX `idx_cols_indexes_name` ON `cols_indexes` (`name`) WHERE `name` != ''",
    ],
  });
  const first = await pb.collection('cols_indexes').create({ email: 'a@example.com', name: 'A' });
  const duplicateEmail = await ctx.capture(() =>
    pb.collection('cols_indexes').create({ email: 'a@example.com', name: 'B' }),
  );
  const updated = await pb.collections.update(created.id, {
    indexes: [
      ...created.indexes,
      'CREATE INDEX `idx_cols_indexes_name_email` ON `cols_indexes` (`name`, `email`)',
    ],
  });
  const fetched = await pb.collections.getOne(created.id);
  return { created, first, duplicateEmail, updated, fetched };
}
