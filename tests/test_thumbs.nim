import std/[unittest, strutils]
import coronet/tools/thumbs

# The stb implementation is linked via coronet/tools/thumbs; declare the
# writer/loader entry points needed to build fixtures and inspect results.
type
  WriteFunc = proc (context: pointer, data: pointer, size: cint) {.cdecl.}

{.push importc, cdecl.}
proc stbi_load_from_memory(buffer: ptr uint8, len: cint,
                           x, y, channelsInFile: ptr cint,
                           desiredChannels: cint): ptr uint8
proc stbi_image_free(p: pointer)
proc stbi_write_png_to_func(callback: WriteFunc, context: pointer,
                            w, h, comp: cint, data: pointer,
                            strideInBytes: int): cint
proc stbi_write_jpg_to_func(callback: WriteFunc, context: pointer,
                            x, y, comp: cint, data: pointer,
                            quality: cint): cint
{.pop.}

proc writeCb(context: pointer, data: pointer, size: cint) {.cdecl.} =
  if size <= 0: return
  let s = cast[ptr string](context)
  let oldLen = s[].len
  s[].setLen(oldLen + int(size))
  copyMem(addr s[][oldLen], data, int(size))

proc makeRgba(w, h: int): string =
  ## Deterministic RGBA gradient fixture (opaque unless overridden).
  result = newString(w * h * 4)
  for y in 0 ..< h:
    for x in 0 ..< w:
      let i = (y * w + x) * 4
      result[i] = char((x * 255) div max(1, w - 1))
      result[i + 1] = char((y * 255) div max(1, h - 1))
      result[i + 2] = char((x + y) mod 256)
      result[i + 3] = char(255)

proc encodePng(w, h: int, rgba: string): string =
  check rgba.len == w * h * 4
  var encoded = ""
  let ok = stbi_write_png_to_func(writeCb, cast[pointer](addr encoded),
                                  cint(w), cint(h), 4,
                                  unsafeAddr rgba[0], w * 4)
  check ok != 0
  encoded

proc encodeJpeg(w, h: int, rgba: string): string =
  check rgba.len == w * h * 4
  var rgb = newString(w * h * 3)
  for i in 0 ..< w * h:
    rgb[i * 3] = rgba[i * 4]
    rgb[i * 3 + 1] = rgba[i * 4 + 1]
    rgb[i * 3 + 2] = rgba[i * 4 + 2]
  var encoded = ""
  let ok = stbi_write_jpg_to_func(writeCb, cast[pointer](addr encoded),
                                  cint(w), cint(h), 3,
                                  unsafeAddr rgb[0], 95)
  check ok != 0
  encoded

proc loadRgba(data: string): tuple[w, h: int, pixels: string] =
  var w, h, ch: cint
  let p = stbi_load_from_memory(cast[ptr uint8](unsafeAddr data[0]),
                                cint(data.len), addr w, addr h, addr ch, 4)
  if p == nil:
    raise newException(ValueError, "test image decode failed")
  try:
    result.w = int(w)
    result.h = int(h)
    result.pixels = newString(int(w) * int(h) * 4)
    copyMem(addr result.pixels[0], p, result.pixels.len)
  finally:
    stbi_image_free(p)

suite "thumbnails":
  test "size validation":
    let png = encodePng(4, 4, makeRgba(4, 4))
    for bad in ["", "bad", "100", "100x", "x100", "100x100x", "0x0",
                "0x0t", "0x0b", "0x0f", "-1x10", "10x10tt", "10.5x10"]:
      expect ValueError:
        discard createThumb(png, bad, "image/png")
    expect ValueError:
      discard createThumb("not an image at all", "100x100", "image/png")
    expect ValueError:
      discard createThumb("", "100x100", "image/png")

  test "PNG size modes match PocketBase geometry (40x20 source)":
    let src = encodePng(40, 20, makeRgba(40, 20))
    let cases = [
      ("0x10", 20, 10),
      ("20x0", 20, 10),
      ("0x5", 10, 5),
      ("10x0", 10, 5),
      ("0x10t", 20, 10),   # width==0 ignores the anchor suffix, like PB
      ("20x20", 20, 20),
      ("20x20t", 20, 20),
      ("20x20b", 20, 20),
      ("20x20f", 20, 10),  # fit keeps aspect ratio
      ("10x100", 10, 100),
      ("10x100t", 10, 100),
      ("100x100", 100, 100),  # Fill upscales
      ("100x100f", 40, 20),   # Fit never upscales
      ("30x10f", 20, 10),
      ("15x100f", 15, 7),
      ("30x100f", 30, 15),
      ("100x10f", 20, 10),
    ]
    for (size, expW, expH) in cases:
      let (data, ct) = createThumb(src, size, "image/png")
      check ct == "image/png"
      check data.startsWith("\x89PNG\r\n\x1a\n")
      let info = loadRgba(data)
      check info.w == expW
      check info.h == expH

  test "PNG size modes match PocketBase geometry (200x100 source)":
    let src = encodePng(200, 100, makeRgba(200, 100))
    let cases = [
      ("50x50", 50, 50),
      ("50x50t", 50, 50),
      ("50x50b", 50, 50),
      ("50x50f", 50, 25),
      ("0x50", 100, 50),
      ("50x0", 50, 25),
      ("300x300", 300, 300),
      ("300x300f", 200, 100), # no upscale
      ("150x150f", 150, 75),
      ("400x100f", 200, 100),
    ]
    for (size, expW, expH) in cases:
      let (data, ct) = createThumb(src, size, "image/png")
      check ct == "image/png"
      let info = loadRgba(data)
      check info.w == expW
      check info.h == expH

  test "PNG size modes match PocketBase geometry (100x200 source)":
    let src = encodePng(100, 200, makeRgba(100, 200))
    let cases = [
      ("50x50", 50, 50),
      ("50x50t", 50, 50),
      ("50x50b", 50, 50),
      ("50x50f", 25, 50),
      ("0x100", 50, 100),
      ("100x0", 100, 200),
      ("150x300f", 100, 200), # source fits, no upscale
    ]
    for (size, expW, expH) in cases:
      let (data, ct) = createThumb(src, size, "image/png")
      check ct == "image/png"
      let info = loadRgba(data)
      check info.w == expW
      check info.h == expH

  test "alpha channel is preserved in PNG output":
    var pixels = newString(2 * 2 * 4)
    let alpha = [0'u8, 10'u8, 128'u8, 255'u8]
    for i in 0 ..< 4:
      pixels[i * 4] = char(200 - i * 10)
      pixels[i * 4 + 1] = char(50 + i * 20)
      pixels[i * 4 + 2] = char(i * 30)
      pixels[i * 4 + 3] = char(alpha[i])
    let src = encodePng(2, 2, pixels)
    let (data, ct) = createThumb(src, "2x2", "image/png")
    check ct == "image/png"
    let info = loadRgba(data)
    check info.w == 2 and info.h == 2
    for i in 0 ..< 4:
      check uint8(info.pixels[i * 4 + 3]) == alpha[i]
      check info.pixels[i * 4 ..< i * 4 + 3] == pixels[i * 4 ..< i * 4 + 3]

  test "JPEG output uses JPEG format and PB quality/defaults":
    let src = encodePng(40, 20, makeRgba(40, 20))
    let (data, ct) = createThumb(src, "20x20", "image/jpeg")
    check ct == "image/jpeg"
    check data.startsWith("\xFF\xD8\xFF")
    let info = loadRgba(data)
    check info.w == 20
    check info.h == 20

    let jpgSrc = encodeJpeg(40, 20, makeRgba(40, 20))
    let (jdat, jct) = createThumb(jpgSrc, "0x10", "image/jpeg")
    check jct == "image/jpeg"
    check jdat.startsWith("\xFF\xD8\xFF")
    let jinfo = loadRgba(jdat)
    check jinfo.w == 20
    check jinfo.h == 10

  test "webp/gif/bmp inputs fall back to PNG output and content type":
    let src = encodePng(40, 20, makeRgba(40, 20))
    for inputCt in ["image/webp", "image/gif", "image/bmp", "image/jpg"]:
      let (data, ct) = createThumb(src, "20x20", inputCt)
      check ct == "image/png"
      check data.startsWith("\x89PNG\r\n\x1a\n")
      let info = loadRgba(data)
      check info.w == 20
      check info.h == 20

suite "thumbs limits":
  test "huge declared dimensions are refused before decoding":
    # minimal PNG header declaring 8000x9000 (72 MP) (IHDR only, no image data)
    var png = "\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"
    for v in [8000'u32, 9000'u32]:
      png.add char((v shr 24) and 0xff)
      png.add char((v shr 16) and 0xff)
      png.add char((v shr 8) and 0xff)
      png.add char(v and 0xff)
    png.add "\x08\x06\x00\x00\x00" & "\x00\x00\x00\x00"
    png.add "\x00\x00\x00\x00IDAT\x00\x00\x00\x00"  # stb scans up to the first IDAT
    expect ValueError:
      discard createThumb(png, "100x100", "image/png")
    try:
      discard createThumb(png, "100x100", "image/png")
    except ValueError as e:
      check "too large" in e.msg
