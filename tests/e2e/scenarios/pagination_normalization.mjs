export const name = 'pagination_normalization';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'page_normalize',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  for (const title of ['n1', 'n2', 'n3']) {
    await pb.collection('page_normalize').create({ title });
  }
  const zeroPage = await pb.collection('page_normalize').getList(1, 10, {
    sort: 'title',
    query: { page: '0' },
  });
  const zeroPerPage = await pb.collection('page_normalize').getList(1, 2, {
    sort: 'title',
    query: { perPage: '0' },
  });
  const hugePerPage = await pb.collection('page_normalize').getList(1, 2, {
    sort: 'title',
    query: { perPage: '5000' },
  });
  const negativePage = await pb.collection('page_normalize').getList(1, 10, {
    sort: 'title',
    query: { page: '-3' },
  });
  const invalidPage = await ctx.capture(() =>
    pb.collection('page_normalize').getList(1, 10, { query: { page: 'abc' } }),
  );
  const invalidPerPage = await ctx.capture(() =>
    pb.collection('page_normalize').getList(1, 10, { query: { perPage: 'abc' } }),
  );
  const invalidSkipTotal = await ctx.capture(() =>
    pb.collection('page_normalize').getList(1, 10, { query: { skipTotal: 'notabool' } }),
  );
  const strip = (r) =>
    r && r.items ? { ...r, items: r.items.map((x) => x.title) } : r;
  return {
    zeroPage: strip(zeroPage),
    zeroPerPage: strip(zeroPerPage),
    hugePerPage: strip(hugePerPage),
    negativePage: strip(negativePage),
    invalidPage,
    invalidPerPage,
    invalidSkipTotal,
  };
}
