export const name = 'users_otp_auth_success';
export const requiresMail = true;

export async function run(pb, ctx) {
  const collection = 'users_otp_auth_success';
  await pb.collections.create({
    name: collection,
    type: 'auth',
    otp: { enabled: true, duration: 180, length: 8 },
  });
  const email = ctx.mail.address('otp_auth_success');
  await pb.collection(collection).create({
    email,
    password: 'password123',
    passwordConfirm: 'password123',
  });

  const guest = ctx.guest();
  const requested = await guest.collection(collection).requestOTP(email);
  const message = await ctx.mail.waitFor({
    to: email,
    subjectIncludes: 'OTP for',
  });
  const code = ctx.mail.extractOTP(message, 8);
  const wrongCode = (code[0] === '0' ? '1' : '0') + code.slice(1);

  const wrong = await ctx.capture(() =>
    ctx.guest().collection(collection).authWithOTP(requested.otpId, wrongCode),
  );
  const success = await ctx.capture(() =>
    ctx.guest().collection(collection).authWithOTP(requested.otpId, code),
  );
  const reused = await ctx.capture(() =>
    ctx.guest().collection(collection).authWithOTP(requested.otpId, code),
  );

  return ctx.mail.canonicalize({
    requested,
    wrong,
    success,
    reused,
  });
}
