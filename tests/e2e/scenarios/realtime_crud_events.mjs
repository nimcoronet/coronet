export const name = 'realtime_crud_events';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'rt_crud',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'created', type: 'autodate', onCreate: true },
      { name: 'updated', type: 'autodate', onCreate: true, onUpdate: true },
    ],
    listRule: '',
    viewRule: '',
  });

  const events = [];
  let unsubscribe = null;
  try {
    unsubscribe = await ctx.withTimeout(
      pb.collection('rt_crud').subscribe('*', (event) => {
        events.push(event);
      }),
      7000,
      'realtime subscribe',
    );
    const created = await pb.collection('rt_crud').create({ title: 'created' });
    await ctx.waitFor(() => events.some((e) => e.action === 'create'), { timeout: 5000 });
    await ctx.sleep(5);
    const updated = await pb.collection('rt_crud').update(created.id, { title: 'updated' });
    await ctx.waitFor(() => events.some((e) => e.action === 'update'), { timeout: 5000 });
    await ctx.sleep(5);
    await pb.collection('rt_crud').delete(created.id);
    await ctx.waitFor(() => events.some((e) => e.action === 'delete'), { timeout: 5000 });
    await ctx.sleep(100);
    return {
      clientId: pb.realtime.clientId,
      events,
      updated,
    };
  } catch (err) {
    return {
      subscribeError: err?.message || String(err),
      clientId: pb.realtime.clientId,
      events,
    };
  } finally {
    if (unsubscribe) {
      try {
        await unsubscribe();
      } catch {
        /* ignore */
      }
    }
    try {
      await pb.realtime.unsubscribe();
    } catch {
      /* ignore */
    }
  }
}
