export const name = 'collections_dry_run_view';

export async function run(pb, ctx) {
  const valid = await ctx.capture(() =>
    pb.send('/api/collections/meta/dry-run-view', {
      method: 'POST',
      body: { query: 'select 1 as id' },
    }),
  );
  const invalid = await ctx.capture(() =>
    pb.send('/api/collections/meta/dry-run-view', {
      method: 'POST',
      body: { query: 'create table nope (x int)' },
    }),
  );
  const empty = await ctx.capture(() =>
    pb.send('/api/collections/meta/dry-run-view', {
      method: 'POST',
      body: { query: '' },
    }),
  );
  return { valid, invalid, empty };
}
