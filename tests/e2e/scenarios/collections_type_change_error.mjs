export const name = 'collections_type_change_error';

export async function run(pb, ctx) {
  const created = await pb.collections.create({
    name: 'cols_typechange',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  const typeChange = await ctx.capture(() =>
    pb.collections.update(created.id, { type: 'auth' }),
  );
  const idChange = await ctx.capture(() =>
    pb.collections.update(created.id, { id: 'otherid1234567' }),
  );
  const systemChange = await ctx.capture(() =>
    pb.collections.update(created.id, { system: true }),
  );
  const after = await pb.collections.getOne(created.id);
  return { typeChange, idChange, systemChange, after };
}
