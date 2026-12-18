export const name = 'records_password_field';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'rec_password',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'pin', type: 'password', min: 4, max: 20, cost: 4, pattern: '^[0-9]+$' },
    ],
  });
  const created = await pb.collection('rec_password').create({ title: 'vault', pin: '1234' });
  const fetched = await pb.collection('rec_password').getOne(created.id);
  const tooShort = await ctx.capture(() =>
    pb.collection('rec_password').create({ title: 'bad', pin: '12' }),
  );
  const badPattern = await ctx.capture(() =>
    pb.collection('rec_password').create({ title: 'bad', pin: 'abcd' }),
  );
  const updated = await pb.collection('rec_password').update(created.id, { pin: '567890' });
  return { created, fetched, tooShort, badPattern, updated };
}
