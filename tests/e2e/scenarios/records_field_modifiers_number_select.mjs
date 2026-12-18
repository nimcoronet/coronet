export const name = 'records_field_modifiers_number_select';

export async function run(pb) {
  await pb.collections.create({
    name: 'rec_modifiers',
    type: 'base',
    fields: [
      { name: 'n', type: 'number' },
      { name: 'tags', type: 'select', values: ['a', 'b', 'c', 'd'], maxSelect: 3 },
    ],
  });
  const created = await pb.collection('rec_modifiers').create({ n: 10, tags: ['a', 'b'] });
  const addNumber = await pb.collection('rec_modifiers').update(created.id, { 'n+': 5 });
  const subNumber = await pb.collection('rec_modifiers').update(created.id, { 'n-': 3 });
  const prependRemove = await pb.collection('rec_modifiers').update(created.id, {
    '+tags': 'c',
    'tags-': 'a',
  });
  const append = await pb.collection('rec_modifiers').update(created.id, { 'tags+': 'd' });
  const normalize = await pb.collection('rec_modifiers').update(created.id, {
    tags: ['b', 'b', 'a'],
  });
  const subtractMissing = await pb.collection('rec_modifiers').update(created.id, {
    'tags-': 'zzz',
  });
  return {
    created,
    addNumber,
    subNumber,
    prependRemove,
    append,
    normalize,
    subtractMissing,
  };
}
