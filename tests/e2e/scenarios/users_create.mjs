export const name = 'users_create';

export async function run(pb) {
  const user = await pb.collection('users').create({
    email: 'users_create_alice@example.com',
    password: 'password123',
    passwordConfirm: 'password123',
    name: 'Alice',
    emailVisibility: false,
  });
  const visibleUser = await pb.collection('users').create({
    email: 'users_create_bob@example.com',
    password: 'password123',
    passwordConfirm: 'password123',
    name: 'Bob',
    emailVisibility: true,
    verified: true,
  });
  const fetched = await pb.collection('users').getOne(user.id);
  return { user, visibleUser, fetched };
}
