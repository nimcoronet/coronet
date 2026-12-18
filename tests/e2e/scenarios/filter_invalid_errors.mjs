export const name = 'filter_invalid_errors';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'flt_invalid',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  const errors = {};
  const cases = {
    incomplete: 'title = ',
    unknownField: "unknownfield = 'x'",
    badJoin: "title = 'x' &&",
    badGroup: "(title = 'x'",
    unknownFunction: "foo(title) = 'x'",
  };
  for (const [key, filter] of Object.entries(cases)) {
    errors[key] = await ctx.capture(() => pb.collection('flt_invalid').getList(1, 10, { filter }));
  }
  errors.badSort = await ctx.capture(() =>
    pb.collection('flt_invalid').getList(1, 10, { sort: 'unknownfield' }),
  );
  errors.badPage = await ctx.capture(() =>
    pb.collection('flt_invalid').getList(1, 10, { query: { page: 'abc' } }),
  );
  return errors;
}
