export const name = 'records_validation_errors';

export async function run(pb, ctx) {
  const target = await pb.collections.create({
    name: 'rec_val_target',
    type: 'base',
    fields: [{ name: 'label', type: 'text' }],
  });
  await pb.collections.create({
    name: 'rec_validation',
    type: 'base',
    fields: [
      {
        name: 'title',
        type: 'text',
        required: true,
        min: 2,
        max: 5,
        pattern: '^[a-z]+$',
      },
      { name: 'n', type: 'number', min: 1, max: 10, onlyInt: true, required: true },
      { name: 'flag', type: 'bool', required: true },
      { name: 'email', type: 'email', required: true },
      { name: 'url', type: 'url', required: true },
      {
        name: 'due',
        type: 'date',
        min: '2020-01-01 00:00:00.000Z',
        max: '2021-01-01 00:00:00.000Z',
      },
      { name: 'choice', type: 'select', values: ['a', 'b'], maxSelect: 1, required: true },
      { name: 'j', type: 'json', required: true, maxSize: 10 },
      {
        name: 'parent',
        type: 'relation',
        collectionId: target.id,
        maxSelect: 1,
        required: true,
      },
      { name: 'loc', type: 'geoPoint', required: true },
    ],
  });

  const empty = await ctx.capture(() => pb.collection('rec_validation').create({}));
  const invalid = await ctx.capture(() =>
    pb.collection('rec_validation').create({
      title: 'TOO-LONG!',
      n: 2.5,
      flag: false,
      email: 'not-an-email',
      url: 'not a url',
      due: '2022-01-01T00:00:00Z',
      choice: 'zzz',
      j: '{"too":"long string"}',
      parent: 'missingrelrec12',
      loc: { lon: 500, lat: 100 },
    }),
  );
  const tooLongText = await ctx.capture(() =>
    pb.collection('rec_validation').create({
      title: 'abcdef',
      n: 3,
      flag: true,
      email: 'ok@example.com',
      url: 'https://example.com',
      choice: 'a',
      j: { ok: 1 },
      parent: 'missingrelrec12',
      loc: { lon: 1, lat: 2 },
    }),
  );
  const minLength = await ctx.capture(() =>
    pb.collection('rec_validation').create({
      title: 'a',
      n: 0,
      flag: true,
      email: 'ok@example.com',
      url: 'https://example.com',
      choice: 'a',
      j: { ok: 1 },
      parent: 'missingrelrec12',
      loc: { lon: 1, lat: 2 },
    }),
  );
  return { empty, invalid, tooLongText, minLength };
}
