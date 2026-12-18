export const name = 'records_field_normalization';

export async function run(pb) {
  await pb.collections.create({
    name: 'rec_normalize',
    type: 'base',
    fields: [
      { name: 'only_int', type: 'number', onlyInt: true },
      { name: 'dec', type: 'number' },
      { name: 'flag', type: 'bool' },
      { name: 'multi', type: 'select', values: ['1', '2', 'x', 'true'], maxSelect: 3 },
      { name: 'dt', type: 'date' },
      { name: 'j', type: 'json' },
      { name: 't', type: 'text' },
      { name: 'loc', type: 'geoPoint' },
    ],
  });
  const record = await pb.collection('rec_normalize').create({
    only_int: 2,
    dec: '12.5',
    flag: 'true',
    multi: ['x', '1', 'x'],
    dt: '2024-01-02',
    j: '{"k":1}',
    t: 123,
    loc: { lon: 10, lat: 20 },
  });
  const record2 = await pb.collection('rec_normalize').create({
    only_int: 0,
    dec: false,
    flag: 1,
    multi: 'x',
    dt: '2024-06-07 08:09:10.123Z',
    j: 'plain string',
    t: '',
    loc: '',
  });
  return { record, record2 };
}
