import { fetchResult } from '../lib/helpers.mjs';

export const name = 'files_missing_errors';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'files_missing',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      { name: 'f', type: 'file', maxSelect: 1, maxSize: 1000 },
    ],
  });
  const record = await pb.collection('files_missing').create({ title: 'no file' });

  const missingFile = await fetchResult(
    `${ctx.baseUrl}/api/files/files_missing/${record.id}/missing.txt`,
  );
  const missingRecord = await fetchResult(
    `${ctx.baseUrl}/api/files/files_missing/missing12345678/missing.txt`,
  );
  const missingCollection = await fetchResult(
    `${ctx.baseUrl}/api/files/files_no_collection/${record.id}/missing.txt`,
  );
  const emptyRecordId = await fetchResult(
    `${ctx.baseUrl}/api/files/files_missing//missing.txt`,
  );
  return { record, missingFile, missingRecord, missingCollection, emptyRecordId };
}
