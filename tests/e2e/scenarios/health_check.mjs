export const name = 'health_check';

export async function run(pb, ctx) {
  const guest = ctx.guest();
  const check = await guest.health.check();
  const head = await fetch(`${ctx.baseUrl}/api/health`, { method: 'HEAD' });
  const headStatus = head.status;
  const get = await fetch(`${ctx.baseUrl}/api/health`);
  const getBody = await get.json();
  return { check, headStatus, getStatus: get.status, getBody };
}
