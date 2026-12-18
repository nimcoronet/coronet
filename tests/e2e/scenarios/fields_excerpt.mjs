export const name = 'fields_excerpt';

export async function run(pb) {
  await pb.collections.create({
    name: 'pick_excerpt',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'html', type: 'editor' },
    ],
  });
  await pb.collection('pick_excerpt').create({
    title: 'Plain title',
    html: '<p>Hello <b>world</b> &amp; friends</p><script>bad()</script>',
  });
  const shortNoEllipsis = await pb.collection('pick_excerpt').getList(1, 10, {
    fields: 'id,title,html:excerpt(10)',
  });
  const shortEllipsis = await pb.collection('pick_excerpt').getList(1, 10, {
    fields: 'id,html:excerpt(10,true)',
  });
  const longEllipsis = await pb.collection('pick_excerpt').getList(1, 10, {
    fields: 'html:excerpt(100,true),title:excerpt(5,true)',
  });
  return { shortNoEllipsis, shortEllipsis, longEllipsis };
}
