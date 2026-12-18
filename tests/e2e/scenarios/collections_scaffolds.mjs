export const name = 'collections_scaffolds';

export async function run(pb) {
  const scaffolds = await pb.collections.getScaffolds();
  return scaffolds;
}
