export const name = 'crons_run';

export async function run(pb, ctx) {
  const missing = await ctx.capture(() => pb.crons.run('does_not_exist_job'));
  const cleanup = await ctx.capture(() => pb.crons.run('__pbLogsCleanup__'));
  return { missing, cleanup };
}
