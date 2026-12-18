export const name = 'collections_validation_auth_fields';

export async function run(pb, ctx) {
  const reservedAuthField = await ctx.capture(() =>
    pb.collections.create({
      name: 'cols_bad_authfield',
      type: 'auth',
      fields: [{ name: 'oldPassword', type: 'text' }],
    }),
  );
  const invalidAuthOption = await ctx.capture(() =>
    pb.collections.create({
      name: 'cols_bad_authtoken',
      type: 'auth',
      authToken: { duration: 1 },
      passwordAuth: { enabled: true, identityFields: ['missing'] },
    }),
  );
  const invalidRule = await ctx.capture(() =>
    pb.collections.create({
      name: 'cols_bad_rule',
      type: 'base',
      listRule: 'title = ',
    }),
  );
  return { reservedAuthField, invalidAuthOption, invalidRule };
}
