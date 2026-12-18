export const name = 'expand_nested';

export async function run(pb) {
  const c = await pb.collections.create({
    name: 'exp_nested_c',
    type: 'base',
    fields: [{ name: 'label', type: 'text' }],
  });
  const cRec = await pb.collection('exp_nested_c').create({ label: 'deep' });
  const b = await pb.collections.create({
    name: 'exp_nested_b',
    type: 'base',
    fields: [
      { name: 'label', type: 'text' },
      { name: 'c', type: 'relation', collectionId: c.id, maxSelect: 1 },
    ],
  });
  const bRec = await pb.collection('exp_nested_b').create({ label: 'mid', c: cRec.id });
  const a = await pb.collections.create({
    name: 'exp_nested_a',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'b', type: 'relation', collectionId: b.id, maxSelect: 1 },
    ],
  });
  await pb.collection('exp_nested_a').create({ title: 'top', b: bRec.id });

  const nested = await pb.collection('exp_nested_a').getFirstListItem("title = 'top'", {
    expand: 'b.c',
  });
  const invalidPath = await pb.collection('exp_nested_a').getFirstListItem("title = 'top'", {
    expand: 'b.missing',
  });
  const wildcardish = await pb.collection('exp_nested_a').getFirstListItem("title = 'top'", {
    expand: 'b,b.c',
  });
  return { nested, invalidPath, wildcardish };
}
