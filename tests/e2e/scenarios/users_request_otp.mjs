export const name = 'users_request_otp';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'users_otp',
    type: 'auth',
    otp: { enabled: true, duration: 180, length: 8 },
  });
  await pb.collection('users_otp').create({
    email: 'users_otp@example.com',
    password: 'password123',
    passwordConfirm: 'password123',
  });
  const guest = ctx.guest();
  const existing = await ctx.capture(() =>
    guest.collection('users_otp').requestOTP('users_otp@example.com'),
  );
  const unknown = await ctx.capture(() =>
    guest.collection('users_otp').requestOTP('users_otp_missing@example.com'),
  );
  const invalidEmail = await ctx.capture(() =>
    guest.collection('users_otp').requestOTP('not-an-email'),
  );
  return { existing, unknown, invalidEmail };
}
