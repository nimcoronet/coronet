import { fetchResult, createUser, signInUser } from '../lib/helpers.mjs';

export const name = 'files_protected';

export async function run(pb, ctx) {
  const usersCollection = await pb.collections.getOne('users');
  await pb.collections.create({
    name: 'files_protected',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      {
        name: 'owner',
        type: 'relation',
        collectionId: usersCollection.id,
        maxSelect: 1,
      },
      {
        name: 'secret',
        type: 'file',
        maxSelect: 1,
        maxSize: 100000,
        protected: true,
      },
    ],
    listRule: 'owner = @request.auth.id',
    viewRule: 'owner = @request.auth.id',
  });

  const ownerEmail = 'files_protected_owner@example.com';
  const otherEmail = 'files_protected_other@example.com';
  const ownerRec = await createUser(pb, ownerEmail);
  await createUser(pb, otherEmail);
  const { client: owner } = await signInUser(ctx, ownerEmail);
  const { client: other } = await signInUser(ctx, otherEmail);

  const fd = new FormData();
  fd.append('title', 'protected doc');
  fd.append('owner', ownerRec.id);
  fd.append('secret', new File(['top secret'], 'secret.txt', { type: 'text/plain' }));
  const record = await pb.collection('files_protected').create(fd);

  const ownerToken = await owner.files.getToken();
  const otherToken = await other.files.getToken();
  const superToken = await pb.files.getToken();
  const guest = ctx.guest();
  const guestToken = await ctx.capture(() => guest.files.getToken());

  const basePath = `/api/files/${record.collectionId}/${record.id}/${encodeURIComponent(record.secret)}`;
  const withToken = async (token, headers) =>
    fetchResult(`${ctx.baseUrl}${basePath}?token=${encodeURIComponent(token)}`, { headers });
  const noToken = await fetchResult(`${ctx.baseUrl}${basePath}`);
  const withAuthHeaderOnly = await fetchResult(`${ctx.baseUrl}${basePath}`, {
    headers: { Authorization: owner.authStore.token },
  });
  const ownerAccess = await withToken(ownerToken);
  const otherAccess = await withToken(otherToken);
  const superAccess = await withToken(superToken);

  return {
    record,
    path: `${basePath.replace(record.collectionId, '__COLL__').replace(record.id, '__REC__')}`,
    guestToken,
    noToken,
    withAuthHeaderOnly,
    ownerAccess,
    otherAccess,
    superAccess,
  };
}
