export const name = 'users_email_change_confirm';
export const requiresMail = true;

export async function run(pb, ctx) {
  const oldEmail = ctx.mail.address('email_change_old');
  const newEmail = ctx.mail.address('email_change_new');
  const password = 'password123';
  const created = await pb.collection('users').create({
    email: oldEmail,
    password,
    passwordConfirm: password,
  });

  const userClient = ctx.guest();
  await userClient.collection('users').authWithPassword(oldEmail, password);

  const requested = await ctx.capture(() => userClient.collection('users').requestEmailChange(newEmail));
  const message = await ctx.mail.waitFor({
    to: newEmail,
    subjectIncludes: 'Confirm your',
  });
  const token = ctx.mail.extractTokenFromLink(message, 'confirm-email-change');

  const wrongPassword = await ctx.capture(() =>
    ctx.guest().collection('users').confirmEmailChange(token, 'wrongpassword123'),
  );
  const confirmed = await ctx.capture(() =>
    ctx.guest().collection('users').confirmEmailChange(token, password),
  );
  const record = await pb.collection('users').getOne(created.id);

  const oldEmailAuth = await ctx.capture(() =>
    ctx.guest().collection('users').authWithPassword(oldEmail, password),
  );
  const newEmailAuth = await ctx.capture(() =>
    ctx.guest().collection('users').authWithPassword(newEmail, password),
  );
  const reusedToken = await ctx.capture(() =>
    ctx.guest().collection('users').confirmEmailChange(token, password),
  );

  return ctx.mail.canonicalize({
    requested,
    wrongPassword,
    confirmed,
    record,
    oldEmailAuth,
    newEmailAuth,
    reusedToken,
  });
}
