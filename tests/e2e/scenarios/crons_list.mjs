export const name = 'crons_list';

export async function run(pb, ctx) {
  const jobs = await pb.crons.getFullList();
  const guest = ctx.guest();
  const guestList = await ctx.capture(() => guest.crons.getFullList());
  return { jobs, guestList };
}
