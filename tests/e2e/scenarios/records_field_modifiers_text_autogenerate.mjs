export const name = 'records_field_modifiers_text_autogenerate';

export async function run(pb) {
  await pb.collections.create({
    name: 'rec_autogen',
    type: 'base',
    fields: [
      {
        name: 'code',
        type: 'text',
        autogeneratePattern: '[A]{3}',
      },
      { name: 'title', type: 'text' },
    ],
  });
  const explicit = await pb.collection('rec_autogen').create({
    title: 'explicit',
    'code:autogenerate': 'pre-',
  });
  const implicit = await pb.collection('rec_autogen').create({ title: 'implicit' });
  const updated = await pb.collection('rec_autogen').update(explicit.id, {
    'code:autogenerate': 'post-',
  });
  return { explicit, implicit, updated };
}
