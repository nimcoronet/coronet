export const name = 'filter_placeholder_escape';

export async function run(pb) {
  await pb.collections.create({
    name: 'flt_escape',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  const titles = ["O'Reilly", 'back\\slash', '100%', 'under_score'];
  for (const title of titles) await pb.collection('flt_escape').create({ title });

  const cases = [
    [pb.filter('title = {:v}', { v: "O'Reilly" }), 'apostrophe'],
    [pb.filter('title = {:v}', { v: 'back\\slash' }), 'backslash'],
    [pb.filter('title ~ {:v}', { v: '100%' }), 'percent'],
    [pb.filter('title ~ {:v}', { v: 'under_' }), 'underscore'],
    [pb.filter('title = {:v} || title = {:v2}', { v: '100%', v2: 'under_score' }), 'or'],
  ];
  const out = {};
  for (const [filter, label] of cases) {
    const list = await pb.collection('flt_escape').getFullList({ filter, sort: 'title' });
    out[label] = list.map((r) => r.title);
  }
  return out;
}
