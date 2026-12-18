export const name = 'rules_auth_rule';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'rules_auth_verified',
    type: 'auth',
    authRule: 'verified = true',
  });
  const user = await pb.collection('rules_auth_verified').create({
    email: 'rules_auth_verified@example.com',
    password: 'password123',
    passwordConfirm: 'password123',
  });

  const guest = ctx.guest();
  const beforeVerify = await ctx.capture(() =>
    guest.collection('rules_auth_verified').authWithPassword(
      'rules_auth_verified@example.com',
      'password123',
    ),
  );

  await pb.collection('rules_auth_verified').update(user.id, { verified: true });
  const afterVerify = await ctx.capture(() =>
    guest.collection('rules_auth_verified').authWithPassword(
      'rules_auth_verified@example.com',
      'password123',
    ),
  );

  await pb.collections.create({
    name: 'rules_auth_null',
    type: 'auth',
    authRule: null,
  });
  const lockedUser = await pb.collection('rules_auth_null').create({
    email: 'rules_auth_null@example.com',
    password: 'password123',
    passwordConfirm: 'password123',
  });
  const lockedAuth = await ctx.capture(() =>
    guest.collection('rules_auth_null').authWithPassword(
      'rules_auth_null@example.com',
      'password123',
    ),
  );
  return { user, beforeVerify, afterVerify, lockedUser, lockedAuth };
}
