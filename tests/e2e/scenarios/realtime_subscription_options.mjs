export const name = 'realtime_subscription_options';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'rt_options',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'category', type: 'text' },
    ],
    listRule: '',
    viewRule: '',
  });

  const events = [];
  let unsubscribe = null;
  try {
    unsubscribe = await ctx.withTimeout(
      pb.collection('rt_options').subscribe(
        '*',
        (event) => {
          events.push(event);
        },
        {
          query: {
            fields: 'id,title',
            filter: "category = 'keep'",
          },
        },
      ),
      7000,
      'realtime subscribe options',
    );
    await pb.collection('rt_options').create({ title: 'skip me', category: 'skip' });
    await pb.collection('rt_options').create({ title: 'keep me', category: 'keep' });
    await ctx.waitFor(() => events.length >= 1, { timeout: 5000 });
    await ctx.sleep(200);
    return { clientId: pb.realtime.clientId, events };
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
