export const name = 'collections_fields_all_types';

export async function run(pb) {
  const target = await pb.collections.create({
    name: 'cols_types_target',
    type: 'base',
    fields: [{ name: 'label', type: 'text' }],
  });

  const created = await pb.collections.create({
    name: 'cols_types_all',
    type: 'base',
    fields: [
      {
        name: 'title',
        type: 'text',
        required: true,
        min: 1,
        max: 100,
        pattern: '^[A-Za-z0-9 ]+$',
        presentable: true,
        help: 'Title help',
      },
      { name: 'score', type: 'number', min: -10, max: 100.5, onlyInt: false },
      { name: 'active', type: 'bool', required: false },
      { name: 'contact', type: 'email', onlyDomains: ['example.com'] },
      { name: 'homepage', type: 'url', exceptDomains: ['evil.com'] },
      { name: 'body', type: 'editor', maxSize: 10000, convertURLs: true },
      {
        name: 'due',
        type: 'date',
        min: '2020-01-01 00:00:00.000Z',
        max: '2030-01-01 00:00:00.000Z',
      },
      { name: 'created_at', type: 'autodate', onCreate: true, onUpdate: false },
      { name: 'updated_at', type: 'autodate', onCreate: true, onUpdate: true },
      { name: 'tags', type: 'select', values: ['a', 'b', 'c'], maxSelect: 2 },
      { name: 'meta', type: 'json', maxSize: 1000 },
      {
        name: 'attachment',
        type: 'file',
        maxSelect: 2,
        maxSize: 100000,
        mimeTypes: ['text/plain'],
        thumbs: ['100x100'],
        protected: false,
      },
      {
        name: 'parent',
        type: 'relation',
        collectionId: target.id,
        maxSelect: 1,
        cascadeDelete: false,
      },
      {
        name: 'parents',
        type: 'relation',
        collectionId: target.id,
        maxSelect: 3,
        minSelect: 0,
      },
      { name: 'pin', type: 'password', min: 4, max: 20, cost: 4, pattern: '^[0-9]+$' },
      { name: 'location', type: 'geoPoint', required: false },
    ],
  });
  return { target, created };
}
