export const name = 'files_multiple_and_modifiers';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'files_mods',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      {
        name: 'files',
        type: 'file',
        maxSelect: 3,
        maxSize: 100000,
        mimeTypes: ['text/plain'],
      },
    ],
  });

  const fd = new FormData();
  fd.append('title', 'first');
  fd.append('files', new File(['a'], 'a.txt', { type: 'text/plain' }));
  fd.append('files', new File(['b'], 'b.txt', { type: 'text/plain' }));
  const created = await pb.collection('files_mods').create(fd);

  const addFd = new FormData();
  addFd.append('files+', new File(['c'], 'c.txt', { type: 'text/plain' }));
  const afterAdd = await pb.collection('files_mods').update(created.id, addFd);

  const removeFirst = await pb.collection('files_mods').update(created.id, {
    'files-': created.files[0],
  });

  const prependFd = new FormData();
  prependFd.append('+files', new File(['d'], 'd.txt', { type: 'text/plain' }));
  const afterPrepend = await pb.collection('files_mods').update(created.id, prependFd);

  const tooManyFd = new FormData();
  tooManyFd.append('files', new File(['e'], 'e.txt', { type: 'text/plain' }));
  tooManyFd.append('files', new File(['f'], 'f.txt', { type: 'text/plain' }));
  const tooMany = await ctx.capture(() =>
    pb.collection('files_mods').update(created.id, tooManyFd),
  );

  const finalRecord = await pb.collection('files_mods').getOne(created.id);
  return {
    created,
    afterAdd,
    removeFirst,
    afterPrepend,
    tooMany,
    finalRecord,
  };
}
