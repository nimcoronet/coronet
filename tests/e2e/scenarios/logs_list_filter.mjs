export const name = 'logs_list_filter';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'logs_probe',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
  });
  const missingId = 'missing12345678';
  const path = `/api/collections/logs_probe/records/${missingId}`;
  await ctx.capture(() => pb.collection('logs_probe').getOne(missingId));

  const filter = `data.url = '${path}'`;
  const list = await ctx.waitFor(
    async () => {
      const res = await pb.logs.getList(1, 5, { filter });
      return res.totalItems > 0 ? res : null;
    },
    { timeout: 12000, interval: 250 },
  );
  const one = await pb.logs.getOne(list.items[0].id);
  const stats = await pb.logs.getStats({ filter });
  const skipTotal = await pb.logs.getList(1, 5, { filter, skipTotal: true });
  return { list, one, stats, skipTotal };
}
