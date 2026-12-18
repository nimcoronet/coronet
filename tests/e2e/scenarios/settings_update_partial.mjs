export const name = 'settings_update_partial';

export async function run(pb) {
  const before = await pb.settings.getAll();
  let updated;
  try {
    updated = await pb.settings.update({
      meta: {
        appName: 'Test App',
        appURL: 'https://example.test',
        senderName: 'Tester',
        senderAddress: 'tester@example.com',
        accentColor: '#123456',
        hideControls: true,
      },
      logs: {
        maxDataSize: 0,
        maxDays: 7,
        minLevel: 1,
        logIP: false,
        logAuthId: true,
      },
    });
  } finally {
    await pb.settings.update({
      meta: before.meta,
      logs: before.logs,
    });
  }
  const restored = await pb.settings.getAll();
  return { before, updated, restored };
}
