export const name = 'settings_validation_errors';

export async function run(pb, ctx) {
  const cases = {
    emptyAppName: { meta: { appName: '' } },
    badAppURL: { meta: { appURL: 'not a url' } },
    badAccentColor: { meta: { accentColor: 'red' } },
    badSenderAddress: { meta: { senderAddress: 'not-an-email' } },
    badBackupCron: { backups: { cron: 'invalid cron' } },
    badSmtp: { smtp: { enabled: true, host: '', port: 0 } },
    badRateLimits: {
      rateLimits: {
        enabled: true,
        rules: [{ label: 'bad rule!', audience: 'nope', duration: 0, maxRequests: 0 }],
      },
    },
    negativeLogs: { logs: { maxDays: -1, maxDataSize: -1 } },
    badBatch: { batch: { enabled: true, maxRequests: -1, timeout: -1, maxBodySize: -1 } },
  };
  const results = {};
  for (const [key, body] of Object.entries(cases)) {
    results[key] = await ctx.capture(() => pb.settings.update(body));
  }
  const after = await pb.settings.getAll();
  return { results, after };
}
