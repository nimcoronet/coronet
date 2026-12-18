export const name = 'fields_invalid';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'pick_invalid',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'html', type: 'editor' },
    ],
  });
  await pb.collection('pick_invalid').create({ title: 'Sample', html: '<p>Hello</p>' });
  const errors = {};
  for (const [key, fields] of Object.entries({
    unknownModifier: 'title:unknown(1)',
    excerptMissingArg: 'html:excerpt',
    excerptZero: 'html:excerpt(0)',
    excerptNegative: 'html:excerpt(-5)',
    excerptTooManyArgs: 'html:excerpt(5,true,extra)',
  })) {
    errors[key] = await ctx.capture(() =>
      pb.collection('pick_invalid').getList(1, 10, { fields }),
    );
  }
  const nonStringLeaf = await pb.collection('pick_invalid').getList(1, 10, {
    fields: 'id,title:excerpt(2,true)',
  });
  return { errors, nonStringLeaf };
}
