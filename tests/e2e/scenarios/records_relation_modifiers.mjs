export const name = 'records_relation_modifiers';

export async function run(pb, ctx) {
  const target = await pb.collections.create({
    name: 'rec_relmod_target',
    type: 'base',
    fields: [{ name: 'label', type: 'text' }],
  });
  const targets = [];
  for (const label of ['one', 'two', 'three', 'four', 'five']) {
    targets.push(await pb.collection('rec_relmod_target').create({ label }));
  }

  await pb.collections.create({
    name: 'rec_relmod_src',
    type: 'base',
    fields: [
      {
        name: 'one',
        type: 'relation',
        collectionId: target.id,
        maxSelect: 1,
      },
      {
        name: 'many',
        type: 'relation',
        collectionId: target.id,
        maxSelect: 4,
      },
    ],
  });
  const created = await pb.collection('rec_relmod_src').create({
    one: targets[0].id,
    many: [targets[0].id, targets[1].id],
  });
  const prependOne = await pb.collection('rec_relmod_src').update(created.id, {
    '+one': targets[2].id,
  });
  const appendMany = await pb.collection('rec_relmod_src').update(created.id, {
    'many+': targets[2].id,
  });
  const prependMany = await pb.collection('rec_relmod_src').update(created.id, {
    '+many': targets[3].id,
  });
  const tooMany = await ctx.capture(() =>
    pb.collection('rec_relmod_src').update(created.id, {
      'many+': targets[4].id,
    }),
  );
  const removeMany = await pb.collection('rec_relmod_src').update(created.id, {
    'many-': targets[0].id,
  });
  const after = await pb.collection('rec_relmod_src').getOne(created.id);
  return {
    targets,
    created,
    prependOne,
    appendMany,
    prependMany,
    tooMany,
    removeMany,
    after,
  };
}
