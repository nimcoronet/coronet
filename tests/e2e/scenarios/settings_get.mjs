export const name = 'settings_get';

export async function run(pb) {
  return pb.settings.getAll();
}
