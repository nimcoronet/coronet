import { fetchResult } from '../lib/helpers.mjs';

export const name = 'files_upload_download';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'files_upload',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      {
        name: 'doc',
        type: 'file',
        maxSelect: 1,
        maxSize: 100000,
        mimeTypes: ['text/plain'],
      },
    ],
  });

  const fd = new FormData();
  fd.append('title', 'text upload');
  fd.append('doc', new File(['hello file\n'], 'Hello World.txt', { type: 'text/plain' }));
  const fileRecord = await pb.collection('files_upload').create(fd);
  const fetched = await pb.collection('files_upload').getOne(fileRecord.id);

  const url = pb.files.getURL(fileRecord, fileRecord.doc);
  const inline = await fetchResult(url);
  const download = await fetchResult(`${url}?download=true`);

  const fd2 = new FormData();
  fd2.append('title', 'blob upload');
  fd2.append('doc', new Blob(['blob content'], { type: 'text/plain' }), 'blob-note.txt');
  const blobRecord = await pb.collection('files_upload').create(fd2);
  const blobUrl = pb.files.getURL(blobRecord, blobRecord.doc);
  const blobDownload = await fetchResult(blobUrl);

  return {
    fileRecord,
    fetched,
    paths: {
      original: url.replace(ctx.baseUrl, ''),
      blob: blobUrl.replace(ctx.baseUrl, ''),
    },
    inline,
    download,
    blobRecord,
    blobDownload,
  };
}
