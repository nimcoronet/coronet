export const name = 'settings_secrets';

export async function run(pb) {
  const before = await pb.settings.getAll();
  try {
    const updated = await pb.settings.update({
      smtp: { ...before.smtp, password: 'new_smtp_password' },
      s3: { ...before.s3, secret: 'new_s3_secret' },
      backups: {
        ...before.backups,
        s3: { ...before.backups.s3, secret: 'new_backups_s3_secret' },
      },
    });
    const fetched = await pb.settings.getAll();
    const flags = {
      smtpUpdatedHasPassword: Object.prototype.hasOwnProperty.call(updated.smtp, 'password'),
      s3UpdatedHasSecret: Object.prototype.hasOwnProperty.call(updated.s3, 'secret'),
      backupsS3UpdatedHasSecret: Object.prototype.hasOwnProperty.call(
        updated.backups.s3,
        'secret',
      ),
      smtpFetchedHasPassword: Object.prototype.hasOwnProperty.call(fetched.smtp, 'password'),
      s3FetchedHasSecret: Object.prototype.hasOwnProperty.call(fetched.s3, 'secret'),
    };
    return { updated, fetched, flags };
  } finally {
    await pb.settings.update({
      smtp: { password: '' },
      s3: { secret: '' },
      backups: { s3: { secret: '' } },
    });
  }
}
