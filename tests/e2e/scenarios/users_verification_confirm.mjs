export const name = 'users_verification_confirm';
export const requiresMail = true;

export async function run(pb, ctx) {
  const email = ctx.mail.address('verification_confirm');
  const created = await pb.collection('users').create({
    email,
    password: 'password123',
    passwordConfirm: 'password123',
  });

  const guest = ctx.guest();
  const requested = await ctx.capture(() =>
    ctx.guest().collection('users').requestVerification(email),
  );
  const message = await ctx.mail.waitFor({
    to: email,
    subjectIncludes: 'Verify your',
  });
  const token = ctx.mail.extractTokenFromLink(message, 'confirm-verification');

  const confirmed = await ctx.capture(() =>
    ctx.guest().collection('users').confirmVerification(token),
  );
  const afterConfirm = await pb.collection('users').getOne(created.id);

  // A valid verification token for an already verified record is still accepted
  // (204, no update), unless the tokenKey was rotated in between.
  const reused = await ctx.capture(() =>
    ctx.guest().collection('users').confirmVerification(token),
  );
  const afterReuse = await pb.collection('users').getOne(created.id);

  return ctx.mail.canonicalize({
    requested,
    confirmed,
    afterConfirm,
    reused,
    afterReuse,
  });
}
