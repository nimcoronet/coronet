export const name = 'users_mfa_password_then_otp';
export const requiresMail = true;

export async function run(pb, ctx) {
  const collection = 'users_mfa_password_otp';
  await pb.collections.create({
    name: collection,
    type: 'auth',
    otp: { enabled: true, duration: 180, length: 8 },
    mfa: { enabled: true, duration: 600 },
  });
  const email = ctx.mail.address('mfa_password_otp');
  const password = 'password123';
  await pb.collection(collection).create({
    email,
    password,
    passwordConfirm: password,
  });

  const passwordStep = await ctx.capture(() =>
    ctx.guest().collection(collection).authWithPassword(email, password),
  );
  const mfaId = passwordStep?.response?.mfaId;

  let otpRequest;
  let mfaOtpAuth;
  if (mfaId) {
    otpRequest = await ctx.capture(() =>
      ctx.guest().collection(collection).requestOTP(email),
    );
    const message = await ctx.mail.waitFor({
      to: email,
      subjectIncludes: 'OTP for',
    });
    const code = ctx.mail.extractOTP(message, 8);
    mfaOtpAuth = await ctx.capture(() =>
      ctx.guest().collection(collection).authWithOTP(otpRequest.otpId, code, {
        query: { mfaId },
      }),
    );
  }

  const record = await pb
    .collection(collection)
    .getFirstListItem(`email = '${email}'`);

  return ctx.mail.canonicalize({
    passwordStep,
    otpRequest,
    mfaOtpAuth,
    record,
  });
}
