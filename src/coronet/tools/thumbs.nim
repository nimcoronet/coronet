## Image thumbnail generation (port of PocketBase's
## `tools/filesystem/filesystem.go` createThumb geometry).
##
## The image decode/resize/encode work is done by the vendored stb C
## libraries in `src/coronet/vendor/stb` (compiled through `stb_impl.c`).

import std/[math, strutils]

{.compile: "../vendor/stb/stb_impl.c".}
when not defined(windows):
  {.passL: "-lm".}

const
  STBIR_RGBA = 4
  JpegQuality = 95
  MaxThumbSourcePixels* = 64_000_000
    ## Refuse to decode larger images: a tiny compressed file can declare huge
    ## dimensions and would otherwise need w*h*4 bytes of memory.

type
  StbiWriteFunc* = proc (context: pointer, data: pointer, size: cint) {.cdecl.}

{.push importc, cdecl.}
proc stbi_load_from_memory(buffer: ptr uint8, len: cint,
                           x, y, channelsInFile: ptr cint,
                           desiredChannels: cint): ptr uint8
proc stbi_image_free(p: pointer)
proc stbi_info_from_memory(buffer: ptr uint8, len: cint,
                           x, y, comp: ptr cint): cint
proc stbi_failure_reason(): cstring
proc stbir_resize_uint8_linear(inputPixels: ptr uint8,
                               inputW, inputH: cint, inputStride: int64,
                               outputPixels: ptr uint8,
                               outputW, outputH: cint, outputStride: int64,
                               pixelLayout: cint): ptr uint8
proc stbi_write_png_to_func(callback: StbiWriteFunc, context: pointer,
                            w, h, comp: cint, data: pointer,
                            strideInBytes: cint): cint
proc stbi_write_jpg_to_func(callback: StbiWriteFunc, context: pointer,
                            x, y, comp: cint, data: pointer,
                            quality: cint): cint
{.pop.}

type
  ThumbImage = object
    w, h: int
    data: seq[uint8]   # RGBA, 4 bytes per pixel

  Anchor = enum
    acCenter, acTop, acBottom

proc writeCallback(context: pointer, data: pointer, size: cint) {.cdecl.} =
  let s = cast[ptr string](context)
  if size <= 0:
    return
  let oldLen = s[].len
  s[].setLen(oldLen + int(size))
  copyMem(addr s[][oldLen], data, int(size))

proc loadImage(original: string): ThumbImage =
  if original.len == 0:
    raise newException(ValueError, "empty image data")
  if original.len > high(cint):
    raise newException(ValueError, "image data is too large")
  var w, h, channels: cint
  if stbi_info_from_memory(cast[ptr uint8](unsafeAddr original[0]),
                           cint(original.len), addr w, addr h, addr channels) == 0:
    raise newException(ValueError, "image decoding failed: unsupported format")
  if w <= 0 or h <= 0 or int64(w) * int64(h) > MaxThumbSourcePixels:
    raise newException(ValueError, "image is too large for a thumbnail: " &
                       $w & "x" & $h)
  let p = stbi_load_from_memory(cast[ptr uint8](unsafeAddr original[0]),
                                cint(original.len),
                                addr w, addr h, addr channels, 4)
  if p == nil:
    var reason = ""
    let rp = stbi_failure_reason()
    if rp != nil: reason = $rp
    raise newException(ValueError, "image decoding failed: " & reason)
  try:
    if w <= 0 or h <= 0:
      raise newException(ValueError, "image decoding failed: invalid dimensions")
    result.w = int(w)
    result.h = int(h)
    result.data = newSeq[uint8](result.w * result.h * 4)
    copyMem(addr result.data[0], p, result.data.len)
  finally:
    stbi_image_free(p)

proc cloneImage(src: ThumbImage): ThumbImage =
  result = src
  result.data = src.data

proc resizeImage(src: ThumbImage, dstW, dstH: int): ThumbImage =
  if dstW < 0 or dstH < 0 or (dstW == 0 and dstH == 0):
    return ThumbImage()
  if src.w <= 0 or src.h <= 0:
    return ThumbImage()
  if dstW == 0 and dstH == 0:
    return ThumbImage()
  var w = dstW
  var h = dstH
  # If new width or height is 0 preserve aspect ratio, minimum 1px.
  if w == 0:
    let tmpW = float64(h) * float64(src.w) / float64(src.h)
    w = int(max(1.0, floor(tmpW + 0.5)))
  if h == 0:
    let tmpH = float64(w) * float64(src.h) / float64(src.w)
    h = int(max(1.0, floor(tmpH + 0.5)))
  if src.w == w and src.h == h:
    return cloneImage(src)
  result.w = w
  result.h = h
  result.data = newSeq[uint8](w * h * 4)
  let outp = stbir_resize_uint8_linear(
    cast[ptr uint8](unsafeAddr src.data[0]), cint(src.w), cint(src.h),
    int64(src.w * 4),
    cast[ptr uint8](addr result.data[0]), cint(w), cint(h),
    int64(w * 4), cint(STBIR_RGBA))
  if outp == nil:
    raise newException(ValueError, "image resize failed")

proc cropImage(src: ThumbImage, x, y, w, h: int): ThumbImage =
  let x0 = max(0, x)
  let y0 = max(0, y)
  let x1 = min(src.w, x + w)
  let y1 = min(src.h, y + h)
  if x1 <= x0 or y1 <= y0:
    return ThumbImage()
  result.w = x1 - x0
  result.h = y1 - y0
  result.data = newSeq[uint8](result.w * result.h * 4)
  let rowBytes = result.w * 4
  for row in 0 ..< result.h:
    let srcOff = ((y0 + row) * src.w + x0) * 4
    let dstOff = row * rowBytes
    copyMem(addr result.data[dstOff], addr src.data[srcOff], rowBytes)

proc cropAnchor(src: ThumbImage, w, h: int, anchor: Anchor): ThumbImage =
  var x = (src.w - w) div 2
  var y: int
  case anchor
  of acTop: y = 0
  of acBottom: y = src.h - h
  of acCenter: y = (src.h - h) div 2
  cropImage(src, x, y, w, h)

proc fitImage(src: ThumbImage, maxW, maxH: int): ThumbImage =
  if maxW <= 0 or maxH <= 0 or src.w <= 0 or src.h <= 0:
    return ThumbImage()
  if src.w <= maxW and src.h <= maxH:
    return cloneImage(src)
  let srcAspect = float64(src.w) / float64(src.h)
  let maxAspect = float64(maxW) / float64(maxH)
  var newW, newH: int
  if srcAspect > maxAspect:
    newW = maxW
    newH = int(float64(newW) / srcAspect)
  else:
    newH = maxH
    newW = int(float64(newH) * srcAspect)
  resizeImage(src, newW, newH)

proc fillImage(src: ThumbImage, dstW, dstH: int, anchor: Anchor): ThumbImage =
  if dstW <= 0 or dstH <= 0 or src.w <= 0 or src.h <= 0:
    return ThumbImage()
  if src.w == dstW and src.h == dstH:
    return cloneImage(src)
  let srcAspect = float64(src.w) / float64(src.h)
  let dstAspect = float64(dstW) / float64(dstH)
  var tmp: ThumbImage
  if src.w >= 100 and src.h >= 100:
    # cropAndResize: crop first then scale down (or up).
    if srcAspect < dstAspect:
      let cropH = float64(src.w) * float64(dstH) / float64(dstW)
      let h = int(max(1.0, cropH) + 0.5)
      tmp = cropAnchor(src, src.w, h, anchor)
    else:
      let cropW = float64(src.h) * float64(dstW) / float64(dstH)
      let w = int(max(1.0, cropW) + 0.5)
      tmp = cropAnchor(src, w, src.h, anchor)
    return resizeImage(tmp, dstW, dstH)
  else:
    # resizeAndCrop: scale first then crop.
    if srcAspect < dstAspect:
      tmp = resizeImage(src, dstW, 0)
    else:
      tmp = resizeImage(src, 0, dstH)
    return cropAnchor(tmp, dstW, dstH, anchor)

proc isDigit(c: char): bool = c in {'0'..'9'}

proc parseThumbSize(thumbSize: string): tuple[width, height: int, kind: char] =
  # Equivalent to Go's regexp `^(\d+)x(\d+)(t|b|f)?$`.
  var i = 0
  let n = thumbSize.len
  let wStart = i
  while i < n and isDigit(thumbSize[i]): inc i
  if i == wStart or i >= n or thumbSize[i] != 'x':
    raise newException(ValueError,
      "thumb size must be in WxH, WxHt, WxHb or WxHf format")
  let wPart = thumbSize[wStart ..< i]
  inc i
  let hStart = i
  while i < n and isDigit(thumbSize[i]): inc i
  if i == hStart:
    raise newException(ValueError,
      "thumb size must be in WxH, WxHt, WxHb or WxHf format")
  let hPart = thumbSize[hStart ..< i]
  var kind = '\0'
  if i < n:
    if thumbSize[i] notin {'t', 'b', 'f'} or i + 1 != n:
      raise newException(ValueError,
        "thumb size must be in WxH, WxHt, WxHb or WxHf format")
    kind = thumbSize[i]
  try:
    result.width = parseInt(wPart)
    result.height = parseInt(hPart)
  except ValueError:
    raise newException(ValueError, "invalid thumb size")
  result.kind = kind
  if result.width == 0 and result.height == 0:
    raise newException(ValueError,
      "thumb width and height cannot be zero at the same time")

proc createThumb*(original: string, thumbSize: string,
                  contentType: string): tuple[data: string,
                                             contentType: string] =
  ## Creates a thumbnail of `original` with PocketBase's geometry rules.
  ## Raises ValueError when the size is invalid or the image can't be decoded.
  let size = parseThumbSize(thumbSize)
  let img = loadImage(original)

  var thumb: ThumbImage
  if size.width == 0 or size.height == 0:
    thumb = resizeImage(img, size.width, size.height)
  else:
    case size.kind
    of 'f':
      thumb = fitImage(img, size.width, size.height)
    of 't':
      thumb = fillImage(img, size.width, size.height, acTop)
    of 'b':
      thumb = fillImage(img, size.width, size.height, acBottom)
    else:
      thumb = fillImage(img, size.width, size.height, acCenter)

  if thumb.w <= 0 or thumb.h <= 0 or thumb.data.len == 0:
    raise newException(ValueError, "image thumbnail is empty")

  var outData = ""
  let ctx = cast[pointer](addr outData)

  case contentType
  of "image/jpeg":
    # JPEG has no alpha channel; drop the alpha bytes before encoding.
    var rgb = newSeq[uint8](thumb.w * thumb.h * 3)
    for i in 0 ..< thumb.w * thumb.h:
      rgb[i * 3] = thumb.data[i * 4]
      rgb[i * 3 + 1] = thumb.data[i * 4 + 1]
      rgb[i * 3 + 2] = thumb.data[i * 4 + 2]
    let ok = stbi_write_jpg_to_func(writeCallback, ctx,
      cint(thumb.w), cint(thumb.h), 3, addr rgb[0], JpegQuality)
    if ok == 0:
      raise newException(ValueError, "failed to encode jpeg thumbnail")
    result = (outData, "image/jpeg")
  else:
    # PNG for png inputs and PB's PNG fallback for webp (and image/jpg).
    # Divergence: PocketBase encodes GIF as GIF and BMP as BMP; stb_image_write
    # is used here only for PNG/JPEG, so gif and bmp inputs fall back to PNG
    # as well (like PB's fallback for unsupported writers).
    let ok = stbi_write_png_to_func(writeCallback, ctx,
      cint(thumb.w), cint(thumb.h), 4, addr thumb.data[0],
      cint(thumb.w * 4))
    if ok == 0:
      raise newException(ValueError, "failed to encode png thumbnail")
    result = (outData, "image/png")
