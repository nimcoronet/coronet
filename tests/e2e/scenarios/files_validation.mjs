import { PNG_1X1_BASE64 } from '../lib/helpers.mjs';

export const name = 'files_validation';

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'files_validate',
    type: 'base',
    fields: [
      {
        name: 'limited',
        type: 'file',
        maxSelect: 1,
        maxSize: 10,
        mimeTypes: ['text/plain'],
      },
      {
        name: 'many',
        type: 'file',
        maxSelect: 2,
        maxSize: 1000,
      },
      {
        name: 'plain',
        type: 'file',
        maxSelect: 1,
        maxSize: 1000,
      },
    ],
  });

  const makeFd = (name, file) => {
    const fd = new FormData();
    fd.append(name, file);
    return fd;
  };

  const tooBig = await ctx.capture(() =>
    pb.collection('files_validate').create(
      makeFd(
        'limited',
        new File(['0123456789ABCDEFGHIJ'], 'big.txt', { type: 'text/plain' }),
      ),
    ),
  );

  const png = Buffer.from(PNG_1X1_BASE64, 'base64');
  const wrongMime = await ctx.capture(() =>
    pb.collection('files_validate').create(
      makeFd('limited', new File([png], 'pixel.png', { type: 'image/png' })),
    ),
  );

  const tooManyFd = new FormData();
  tooManyFd.append('many', new File(['1'], 'one.txt', { type: 'text/plain' }));
  tooManyFd.append('many', new File(['2'], 'two.txt', { type: 'text/plain' }));
  tooManyFd.append('many', new File(['3'], 'three.txt', { type: 'text/plain' }));
  const tooMany = await ctx.capture(() =>
    pb.collection('files_validate').create(tooManyFd),
  );

  const plainFakeName = await ctx.capture(() =>
    pb.collection('files_validate').create({ plain: 'not-uploaded.txt' }),
  );

  const emptyUpload = await ctx.capture(() =>
    pb.collection('files_validate').create(
      makeFd('limited', new File([], 'empty.txt', { type: 'text/plain' })),
    ),
  );

  return { tooBig, wrongMime, tooMany, plainFakeName, emptyUpload };
}
