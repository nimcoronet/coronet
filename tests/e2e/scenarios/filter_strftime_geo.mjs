export const name = 'filter_strftime_geo';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'flt_funcs',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'loc', type: 'geoPoint' },
      { name: 'created', type: 'autodate', onCreate: true },
    ],
  });
  await pb.collection('flt_funcs').create({ title: 'origin', loc: { lon: 0, lat: 0 } });
  await pb.collection('flt_funcs').create({ title: 'near', loc: { lon: 0.1, lat: 0.1 } });
  await pb.collection('flt_funcs').create({ title: 'far', loc: { lon: 10, lat: 10 } });

  const result = {};
  result.strftimeYear = await ctx.capture(async () => {
    const list = await pb.collection('flt_funcs').getFullList({
      filter: "strftime('%Y', created) = strftime('%Y', @now)",
      sort: 'title',
    });
    return list.map((r) => r.title);
  });
  result.strftimeMonth = await ctx.capture(async () => {
    const list = await pb.collection('flt_funcs').getFullList({
      filter: "strftime('%m', created) = strftime('%m', @now)",
      sort: 'title',
    });
    return list.map((r) => r.title);
  });
  result.geoDistance = await ctx.capture(async () => {
    const list = await pb.collection('flt_funcs').getFullList({
      filter: 'geoDistance(loc.lon, loc.lat, 0, 0) < 100',
      sort: 'title',
    });
    return list.map((r) => r.title);
  });
  result.geoDistanceReordered = await ctx.capture(async () => {
    const list = await pb.collection('flt_funcs').getFullList({
      filter: 'geoDistance(loc.lon, loc.lat, 10, 10) < 100',
      sort: 'title',
    });
    return list.map((r) => r.title);
  });
  return result;
}
