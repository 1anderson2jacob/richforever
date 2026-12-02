// Streams the `auctions` array out of a snapshot response one element at a time. Responses can
// exceed 10 MB and the VM has 1 GB of RAM, so the document is never parsed whole.

import { Readable, Writable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import type { ReadableStream as WebReadableStream } from 'node:stream/web';
import StreamJson from 'stream-json';
import Pick from 'stream-json/filters/Pick';
import StreamArray from 'stream-json/streamers/StreamArray';

export async function streamAuctions(
  body: ReadableStream<Uint8Array> | Readable,
  onAuction: (raw: unknown) => void,
): Promise<number> {
  const source = body instanceof Readable ? body : Readable.fromWeb(body as WebReadableStream<Uint8Array>);
  let n = 0;
  await pipeline(
    source,
    StreamJson.parser(),
    Pick.pick({ filter: 'auctions' }),
    StreamArray.streamArray(),
    new Writable({
      objectMode: true,
      write(chunk: { key: number; value: unknown }, _enc, cb) {
        try {
          onAuction(chunk.value);
          n++;
          cb();
        } catch (e) {
          cb(e as Error);
        }
      },
    }),
  );
  return n;
}
