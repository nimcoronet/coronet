## Pure-Nim raw DEFLATE (RFC 1951) decoder.
##
## Supports stored, fixed-Huffman and dynamic-Huffman blocks. This is used by
## `tools/zip` to read deflated zip entries (for example PocketBase backups or
## archives produced by Python/Go zip writers) without adding dependencies.
##
## The decoder enforces an upper bound on the decompressed size to guard
## against decompression bombs.

type
  InflateError* = object of CatchableError

const
  MaxHuffmanBits = 15
  DefaultMaxInflateOutput* = 256 * 1024 * 1024
  LengthBase: array[29, int] = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43,
    51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
  ]
  LengthExtra: array[29, int] = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3,
    4, 4, 4, 4, 5, 5, 5, 5, 0
  ]
  DistBase: array[30, int] = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193,
    12289, 16385, 24577
  ]
  DistExtra: array[30, int] = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8,
    9, 9, 10, 10, 11, 11, 12, 12, 13, 13
  ]
  CodeLengthOrder: array[19, int] = [
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
  ]

type
  BitReader = object
    data: string
    pos: int
    bitBuf: uint64
    bitCount: int

  Huffman = object
    counts: array[MaxHuffmanBits + 1, int]
    symbols: seq[int]

proc unexpectedEof(): ref InflateError =
  newException(InflateError, "unexpected end of deflate stream")

proc ensureBits(r: var BitReader, n: int) =
  while r.bitCount < n:
    if r.pos >= r.data.len:
      raise unexpectedEof()
    r.bitBuf = r.bitBuf or (uint64(ord(r.data[r.pos])) shl r.bitCount)
    inc r.pos
    r.bitCount += 8

proc readBits(r: var BitReader, n: int): int =
  if n == 0:
    return 0
  ensureBits(r, n)
  result = int(r.bitBuf and ((1'u64 shl n) - 1'u64))
  r.bitBuf = r.bitBuf shr n
  r.bitCount -= n

proc readBit(r: var BitReader): int =
  readBits(r, 1)

proc alignToByte(r: var BitReader) =
  let drop = r.bitCount mod 8
  if drop > 0:
    r.bitBuf = r.bitBuf shr drop
    r.bitCount -= drop

proc buildHuffman(lengths: openArray[int]): Huffman =
  var offs: array[MaxHuffmanBits + 1, int]
  for l in lengths:
    if l < 0 or l > MaxHuffmanBits:
      raise newException(InflateError, "invalid huffman code length")
    if l > 0:
      inc result.counts[l]

  var left = 1
  for len in 1 .. MaxHuffmanBits:
    left = left shl 1
    left -= result.counts[len]
    if left < 0:
      raise newException(InflateError, "over-subscribed huffman tree")

  var total = 0
  for len in 1 .. MaxHuffmanBits:
    offs[len] = total
    total += result.counts[len]
  result.symbols = newSeq[int](total)
  for sym, l in lengths:
    if l > 0:
      result.symbols[offs[l]] = sym
      inc offs[l]

proc decodeSymbol(r: var BitReader, h: Huffman): int =
  var code = 0
  var first = 0
  var index = 0
  for len in 1 .. MaxHuffmanBits:
    code = code or r.readBit()
    let count = h.counts[len]
    if code - count < first:
      let idx = index + (code - first)
      if idx < 0 or idx >= h.symbols.len:
        raise newException(InflateError, "invalid huffman symbol")
      return h.symbols[idx]
    index += count
    first += count
    first = first shl 1
    code = code shl 1
  raise newException(InflateError, "invalid huffman code")

proc buildFixedTrees(): tuple[litLen, dist: Huffman] =
  var litLengths = newSeq[int](288)
  for i in 0 .. 143: litLengths[i] = 8
  for i in 144 .. 255: litLengths[i] = 9
  for i in 256 .. 279: litLengths[i] = 7
  for i in 280 .. 287: litLengths[i] = 8
  var distLengths = newSeq[int](32)
  for i in 0 .. 31: distLengths[i] = 5
  result.litLen = buildHuffman(litLengths)
  result.dist = buildHuffman(distLengths)

proc decodeHuffmanBlock(r: var BitReader, output: var string,
                        litLenTree, distTree: Huffman,
                        maxOutputSize: int) =
  while true:
    let sym = decodeSymbol(r, litLenTree)
    if sym < 256:
      if output.len >= maxOutputSize:
        raise newException(InflateError,
          "deflate output exceeds the maximum allowed uncompressed size")
      output.add char(sym)
    elif sym == 256:
      break
    elif sym <= 285:
      let lenIdx = sym - 257
      let length = LengthBase[lenIdx] + readBits(r, LengthExtra[lenIdx])
      let distSym = decodeSymbol(r, distTree)
      if distSym < 0 or distSym > 29:
        raise newException(InflateError, "invalid distance code")
      let distance = DistBase[distSym] + readBits(r, DistExtra[distSym])
      if distance <= 0 or distance > output.len:
        raise newException(InflateError, "distance is too far back")
      if output.len > maxOutputSize - length:
        raise newException(InflateError,
          "deflate output exceeds the maximum allowed uncompressed size")
      for _ in 0 ..< length:
        output.add output[output.len - distance]
    else:
      raise newException(InflateError, "invalid literal/length code")

proc decodeDynamicTrees(r: var BitReader): tuple[litLen, dist: Huffman] =
  let hlit = readBits(r, 5) + 257
  let hdist = readBits(r, 5) + 1
  let hclen = readBits(r, 4) + 4
  if hlit > 286:
    raise newException(InflateError, "too many literal/length codes")
  if hdist > 32:
    raise newException(InflateError, "too many distance codes")

  var codeLengthLengths = newSeq[int](19)
  for i in 0 ..< hclen:
    codeLengthLengths[CodeLengthOrder[i]] = readBits(r, 3)
  let codeLenTree = buildHuffman(codeLengthLengths)

  var lengths = newSeq[int](hlit + hdist)
  var i = 0
  while i < lengths.len:
    let sym = decodeSymbol(r, codeLenTree)
    if sym <= 15:
      lengths[i] = sym
      inc i
    elif sym == 16:
      if i == 0:
        raise newException(InflateError, "invalid repeated code length")
      let repeat = readBits(r, 2) + 3
      if i + repeat > lengths.len:
        raise newException(InflateError, "too many code lengths")
      let prev = lengths[i - 1]
      for _ in 0 ..< repeat:
        lengths[i] = prev
        inc i
    elif sym == 17:
      let repeat = readBits(r, 3) + 3
      if i + repeat > lengths.len:
        raise newException(InflateError, "too many code lengths")
      for _ in 0 ..< repeat:
        lengths[i] = 0
        inc i
    elif sym == 18:
      let repeat = readBits(r, 7) + 11
      if i + repeat > lengths.len:
        raise newException(InflateError, "too many code lengths")
      for _ in 0 ..< repeat:
        lengths[i] = 0
        inc i
    else:
      raise newException(InflateError, "invalid code length symbol")

  var litLengths = newSeq[int](hlit)
  for j in 0 ..< hlit: litLengths[j] = lengths[j]
  var distLengths = newSeq[int](hdist)
  for j in 0 ..< hdist: distLengths[j] = lengths[hlit + j]
  result.litLen = buildHuffman(litLengths)
  result.dist = buildHuffman(distLengths)

proc decodeStoredBlock(r: var BitReader, output: var string,
                       maxOutputSize: int) =
  r.alignToByte()
  let len = readBits(r, 16)
  let nlen = readBits(r, 16)
  if (len xor 0xFFFF) != nlen:
    raise newException(InflateError, "invalid stored block length")
  if output.len > maxOutputSize - len:
    raise newException(InflateError,
      "deflate output exceeds the maximum allowed uncompressed size")
  for _ in 0 ..< len:
    output.add char(readBits(r, 8))

proc inflateRaw*(data: string,
                 maxOutputSize: int = DefaultMaxInflateOutput): string =
  ## Decodes a raw DEFLATE stream (RFC 1951, without zlib/gzip headers).
  ## Raises `InflateError` on malformed input or when the output would exceed
  ## `maxOutputSize` bytes (decompression-bomb guard).
  if maxOutputSize < 0:
    raise newException(InflateError, "invalid maximum output size")
  var r = BitReader(data: data, pos: 0, bitBuf: 0'u64, bitCount: 0)
  var finalBlock = false
  while not finalBlock:
    finalBlock = readBit(r) != 0
    let blockType = readBits(r, 2)
    case blockType
    of 0:
      decodeStoredBlock(r, result, maxOutputSize)
    of 1:
      let trees = buildFixedTrees()
      decodeHuffmanBlock(r, result, trees.litLen, trees.dist, maxOutputSize)
    of 2:
      let trees = decodeDynamicTrees(r)
      decodeHuffmanBlock(r, result, trees.litLen, trees.dist, maxOutputSize)
    else:
      raise newException(InflateError, "invalid deflate block type")
