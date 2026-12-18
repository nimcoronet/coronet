export const name = 'users_create_validation';

export async function run(pb, ctx) {
  const missingPassword = await ctx.capture(() =>
    pb.collection('users').create({ email: 'users_val_missing@example.com' }),
  );
  const mismatch = await ctx.capture(() =>
    pb.collection('users').create({
      email: 'users_val_mismatch@example.com',
      password: 'password123',
      passwordConfirm: 'different123',
    }),
  );
  const shortPassword = await ctx.capture(() =>
    pb.collection('users').create({
      email: 'users_val_short@example.com',
      password: 'short',
      passwordConfirm: 'short',
    }),
  );
  const invalidEmail = await ctx.capture(() =>
    pb.collection('users').create({
      email: 'not-an-email',
      password: 'password123',
      passwordConfirm: 'password123',
    }),
  );
  const duplicate = await pb.collection('users').create({
    email: 'users_val_dup@example.com',
    password: 'password123',
    passwordConfirm: 'password123',
  });
  const duplicateAttempt = await ctx.capture(() =>
    pb.collection('users').create({
      email: 'users_val_dup@example.com',
      password: 'password123',
      passwordConfirm: 'password123',
    }),
  );
  return {
    missingPassword,
    mismatch,
    shortPassword,
    invalidEmail,
    duplicate,
    duplicateAttempt,
  };
}
