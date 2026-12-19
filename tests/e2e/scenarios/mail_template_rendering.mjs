export const name = 'mail_template_rendering';
export const requiresMail = true;

export async function run(pb, ctx) {
  const before = await pb.settings.getAll();
  const appName = 'Mailflows Test App';
  const appUrl = 'https://mailflows.example.test';
  try {
    await pb.settings.update({
      meta: {
        appName,
        appURL: appUrl,
      },
    });

    const collection = 'mail_template_rendering';
    const subjectTemplate = '{APP_NAME}: verify {RECORD:email}';
    const bodyTemplate = [
      '<p>Hello {RECORD:email},</p>',
      '<p>Welcome to {APP_NAME} ({APP_URL}).</p>',
      '<p><a href="{APP_URL}/_/#/auth/confirm-verification/{TOKEN}">Verify</a></p>',
      '<p>Token: {TOKEN}</p>',
    ].join('\n');
    await pb.collections.create({
      name: collection,
      type: 'auth',
      verificationTemplate: {
        subject: subjectTemplate,
        body: bodyTemplate,
      },
    });
    const email = ctx.mail.address('template_rendering');
    await pb.collection(collection).create({
      email,
      password: 'password123',
      passwordConfirm: 'password123',
    });

    const requested = await ctx.capture(() =>
      ctx.guest().collection(collection).requestVerification(email),
    );
    const message = await ctx.mail.waitFor({
      to: email,
      subjectIncludes: appName,
    });
    const subject = ctx.mail.normalizeMailContent(message.Subject, appUrl);
    const text = ctx.mail.normalizeMailContent(ctx.mail.bodyText(message), appUrl);
    const token = ctx.mail.extractTokenFromLink(message, 'confirm-verification');

    return ctx.mail.canonicalize({
      requested,
      subject,
      text,
      hasToken: Boolean(token),
    });
  } finally {
    await pb.settings.update({
      meta: {
        appName: before.meta?.appName,
        appURL: before.meta?.appURL,
      },
    });
  }
}
