export const name = 'collections_delete_system_error';

export async function run(pb, ctx) {
  const mfas = await ctx.capture(() => pb.collections.delete('_mfas'));
  const otps = await ctx.capture(() => pb.collections.delete('_otps'));
  const superusers = await ctx.capture(() => pb.collections.delete('_superusers'));
  return { mfas, otps, superusers };
}
