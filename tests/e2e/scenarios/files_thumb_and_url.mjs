import { fetchResult, PNG_1X1_BASE64 } from '../lib/helpers.mjs';

export const name = 'files_thumb_and_url';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'files_thumb',
    type: 'base',
    fields: [
      { name: 'title', type: 'text' },
      {
        name: 'pic',
        type: 'file',
        maxSelect: 1,
        maxSize: 100000,
        mimeTypes: ['image/png'],
        thumbs: ['100x100', '50x50t'],
      },
    ],
  });
  const png = Buffer.from(PNG_1X1_BASE64, 'base64');
  const fd = new FormData();
  fd.append('title', 'pixel');
  fd.append('pic', new File([png], 'Pixel.png', { type: 'image/png' }));
  const record = await pb.collection('files_thumb').create(fd);

  const url100 = pb.files.getURL(record, record.pic, { thumb: '100x100' });
  const url50t = pb.files.getURL(record, record.pic, { thumb: '50x50t' });
  const urlBadThumb = pb.files.getURL(record, record.pic, { thumb: '999x999' });
  const originalUrl = pb.files.getURL(record, record.pic);

  const thumb100 = await fetchResult(url100);
  const thumb50t = await fetchResult(url50t);
  const badThumb = await fetchResult(urlBadThumb);
  const original = await fetchResult(originalUrl);

  return {
    record,
    paths: {
      thumb100: url100.replace(ctx.baseUrl, ''),
      thumb50t: url50t.replace(ctx.baseUrl, ''),
      badThumb: urlBadThumb.replace(ctx.baseUrl, ''),
      original: originalUrl.replace(ctx.baseUrl, ''),
    },
    thumb100,
    thumb50t,
    badThumb,
    original,
  };
}
