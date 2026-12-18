export const name = 'filter_request_auth';

export async function run(pb) {
  await pb.collections.create({
    name: 'flt_req_auth',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'owner', type: 'text' },
    ],
  });
  const ownerId = pb.authStore.record.id;
  await pb.collection('flt_req_auth').create({ title: 'mine', owner: ownerId });
  await pb.collection('flt_req_auth').create({ title: 'other', owner: 'someoneelse123' });

  const filters = [
    pb.filter('owner = {:id}', { id: ownerId }),
    "@request.auth.email = 'admin@example.com'",
    "@request.method = 'GET'",
    "@request.auth.id != ''",
  ];
  const out = {};
  for (const filter of filters) {
    const list = await pb.collection('flt_req_auth').getFullList({ filter, sort: 'title' });
    out[filter] = list.map((r) => r.title);
  }
  const withQuery = await pb.collection('flt_req_auth').getFullList({
    filter: "@request.query.q = 'yes'",
    sort: 'title',
    query: { q: 'yes' },
  });
  out['query'] = withQuery.map((r) => r.title);
  const withHeader = await pb.collection('flt_req_auth').getFullList({
    filter: "@request.headers.x_test = 'abc'",
    sort: 'title',
    headers: { 'X-Test': 'abc' },
  });
  out['header'] = withHeader.map((r) => r.title);
  return out;
}
