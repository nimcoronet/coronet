export const name = 'records_autodate';

export async function run(pb) {
  await pb.collections.create({
    name: 'rec_autodate',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'born', type: 'autodate', onCreate: true, onUpdate: false },
      { name: 'touched', type: 'autodate', onCreate: true, onUpdate: true },
    ],
  });
  const created = await pb.collection('rec_autodate').create({
    title: 'first',
    born: '2000-01-01 00:00:00.000Z',
    touched: '2000-01-01 00:00:00.000Z',
  });
  const updated = await pb.collection('rec_autodate').update(created.id, {
    title: 'second',
    born: '1999-01-01 00:00:00.000Z',
    touched: '1999-01-01 00:00:00.000Z',
  });
  const bornSame = created.born === updated.born;
  const touchedChanged = created.touched !== updated.touched;
  return { created, updated, bornSame, touchedChanged };
}
