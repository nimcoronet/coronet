export const name = 'users_confirm_invalid_tokens';

export async function run(pb, ctx) {
  const guest = ctx.guest();
  const confirmVerify = await ctx.capture(() =>
    guest.collection('users').confirmVerification('not-a-token'),
  );
  const confirmReset = await ctx.capture(() =>
    guest.collection('users').confirmPasswordReset('not-a-token', 'password123', 'password123'),
  );
  const requestEmailChange = await ctx.capture(() =>
    guest.collection('users').requestEmailChange('new@example.com'),
  );
  const confirmEmailChange = await ctx.capture(() =>
    guest.collection('users').confirmEmailChange('not-a-token', 'password123'),
  );
  return { confirmVerify, confirmReset, requestEmailChange, confirmEmailChange };
}
