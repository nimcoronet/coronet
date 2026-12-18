import { signInUser } from '../lib/helpers.mjs';

export const name = 'users_email_visibility';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'users_visibility',
    type: 'auth',
    listRule: '',
    viewRule: '',
  });
  const hidden = await pb.collection('users_visibility').create({
    email: 'vis_hidden@example.com',
    password: 'password123',
    passwordConfirm: 'password123',
    emailVisibility: false,
  });
  const shown = await pb.collection('users_visibility').create({
    email: 'vis_shown@example.com',
    password: 'password123',
    passwordConfirm: 'password123',
    emailVisibility: true,
  });

  const guest = ctx.guest();
  const guestList = await guest.collection('users_visibility').getFullList({ sort: 'email' });
  const guestGetHidden = await guest.collection('users_visibility').getOne(hidden.id);
  const guestGetShown = await guest.collection('users_visibility').getOne(shown.id);

  const hiddenClient = ctx.guest();
  const hiddenAuth = await hiddenClient
    .collection('users_visibility')
    .authWithPassword('vis_hidden@example.com', 'password123');
  const selfGet = await hiddenClient.collection('users_visibility').getOne(hidden.id);

  const suList = await pb.collection('users_visibility').getFullList({ sort: 'email' });
  return {
    hidden,
    shown,
    guestList,
    guestGetHidden,
    guestGetShown,
    hiddenAuth,
    selfGet,
    suList,
  };
}
