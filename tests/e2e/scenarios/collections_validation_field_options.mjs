export const name = 'collections_validation_field_options';

export async function run(pb, ctx) {
  const selectNoValues = await ctx.capture(() =>
    pb.collections.create({
      name: 'cols_bad_sel',
      type: 'base',
      fields: [{ name: 'tags', type: 'select', values: [] }],
    }),
  );
  const numberRange = await ctx.capture(() =>
    pb.collections.create({
      name: 'cols_bad_num',
      type: 'base',
      fields: [{ name: 'n', type: 'number', min: 10, max: 1 }],
    }),
  );
  const fileBadThumb = await ctx.capture(() =>
    pb.collections.create({
      name: 'cols_bad_file',
      type: 'base',
      fields: [{ name: 'f', type: 'file', thumbs: ['0x0', 'bad'] }],
    }),
  );
  const duplicateFields = await ctx.capture(() =>
    pb.collections.create({
      name: 'cols_bad_dupfield',
      type: 'base',
      fields: [
        { name: 'Title', type: 'text' },
        { name: 'title', type: 'number' },
      ],
    }),
  );
  const reservedField = await ctx.capture(() =>
    pb.collections.create({
      name: 'cols_bad_reserved',
      type: 'base',
      fields: [
        { name: 'id', type: 'text', primaryKey: true },
        { name: 'collectionId', type: 'text' },
      ],
    }),
  );
  const badRelation = await ctx.capture(() =>
    pb.collections.create({
      name: 'cols_bad_rel',
      type: 'base',
      fields: [{ name: 'rel', type: 'relation', collectionId: 'missingrel12345' }],
    }),
  );
  const badTextRegex = await ctx.capture(() =>
    pb.collections.create({
      name: 'cols_bad_regex',
      type: 'base',
      fields: [{ name: 't', type: 'text', pattern: '[unclosed' }],
    }),
  );
  return {
    selectNoValues,
    numberRange,
    fileBadThumb,
    duplicateFields,
    reservedField,
    badRelation,
    badTextRegex,
  };
}
