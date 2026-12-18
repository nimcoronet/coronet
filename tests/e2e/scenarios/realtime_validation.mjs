export const name = 'realtime_validation';

export async function run(pb, ctx) {
  const emptyBody = await ctx.capture(() =>
    pb.send('/api/realtime', { method: 'POST', body: {} }),
  );
  const missingClient = await ctx.capture(() =>
    pb.send('/api/realtime', { method: 'POST', body: { clientId: 'no_such_client', subscriptions: [] } }),
  );
  const tooLongClient = await ctx.capture(() =>
    pb.send('/api/realtime', {
      method: 'POST',
      body: { clientId: 'x'.repeat(300), subscriptions: [] },
    }),
  );
  return { emptyBody, missingClient, tooLongClient };
}
