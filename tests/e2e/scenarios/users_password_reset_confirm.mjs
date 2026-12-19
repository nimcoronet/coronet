export const name = 'users_password_reset_confirm';
export const requiresMail = true;

export async function run(pb, ctx) {
  const email = ctx.mail.address('password_reset_confirm');
  const oldPassword = 'password123';
  const newPassword = 'newpassword456';
  const created = await pb.collection('users').create({
    email,
    password: oldPassword,
    passwordConfirm: oldPassword,
  });

  const preAuth = await ctx.guest().collection('users').authWithPassword(email, oldPassword);

  const requested = await ctx.capture(() =>
    ctx.guest().collection('users').requestPasswordReset(email),
  );
  const message = await ctx.mail.waitFor({
    to: email,
    subjectIncludes: 'Reset your',
  });
  const token = ctx.mail.extractTokenFromLink(message, 'confirm-password-reset');

  const confirmed = await ctx.capture(() =>
    ctx.guest().collection('users').confirmPasswordReset(token, newPassword, newPassword),
  );
  const oldPasswordAuth = await ctx.capture(() =>
    ctx.guest().collection('users').authWithPassword(email, oldPassword),
  );
  const newPasswordAuth = await ctx.capture(() =>
    ctx.guest().collection('users').authWithPassword(email, newPassword),
  );

  // Reusing the reset token after the password change must fail: the tokenKey
  // rotation invalidated it.
  const reusedResetToken = await ctx.capture(() =>
    ctx.guest().collection('users').confirmPasswordReset(
      token,
      'anotherpassword789',
      'anotherpassword789',
    ),
  );

  // An auth token issued before the reset must also be invalidated.
  const oldClient = ctx.guest();
  oldClient.authStore.save(preAuth.token, preAuth.record);
  const oldAuthRefresh = await ctx.capture(() => oldClient.collection('users').authRefresh());

  const record = await pb.collection('users').getOne(created.id);

  return ctx.mail.canonicalize({
    requested,
    confirmed,
    oldPasswordAuth,
    newPasswordAuth,
    reusedResetToken,
    oldAuthRefresh,
    record,
  });
}
