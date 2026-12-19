## MIME type helpers: magic-byte content sniffing and extension mapping.

import std/[strutils, json, unicode]

const DefaultMime* = "application/octet-stream"

const MimeTable = [
  (".xpm", "image/x-xpixmap"),
  (".7z", "application/x-7z-compressed"),
  (".zip", "application/zip"),
  (".xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"),
  (".docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document"),
  (".pptx", "application/vnd.openxmlformats-officedocument.presentationml.presentation"),
  (".epub", "application/epub+zip"),
  (".apk", "application/vnd.android.package-archive"),
  (".jar", "application/jar"),
  (".odt", "application/vnd.oasis.opendocument.text"),
  (".ott", "application/vnd.oasis.opendocument.text-template"),
  (".ods", "application/vnd.oasis.opendocument.spreadsheet"),
  (".ots", "application/vnd.oasis.opendocument.spreadsheet-template"),
  (".odp", "application/vnd.oasis.opendocument.presentation"),
  (".otp", "application/vnd.oasis.opendocument.presentation-template"),
  (".odg", "application/vnd.oasis.opendocument.graphics"),
  (".otg", "application/vnd.oasis.opendocument.graphics-template"),
  (".odf", "application/vnd.oasis.opendocument.formula"),
  (".odc", "application/vnd.oasis.opendocument.chart"),
  (".sxc", "application/vnd.sun.xml.calc"),
  (".pdf", "application/pdf"),
  (".fdf", "application/vnd.fdf"),
  (".msi", "application/x-ms-installer"),
  (".aaf", "application/octet-stream"),
  (".msg", "application/vnd.ms-outlook"),
  (".xls", "application/vnd.ms-excel"),
  (".pub", "application/vnd.ms-publisher"),
  (".ppt", "application/vnd.ms-powerpoint"),
  (".doc", "application/msword"),
  (".ps", "application/postscript"),
  (".psd", "image/vnd.adobe.photoshop"),
  (".p7s", "application/pkcs7-signature"),
  (".ogg", "application/ogg"),
  (".oga", "audio/ogg"),
  (".ogv", "video/ogg"),
  (".png", "image/png"),
  (".jpg", "image/jpeg"),
  (".jxl", "image/jxl"),
  (".jp2", "image/jp2"),
  (".jpf", "image/jpx"),
  (".jpm", "image/jpm"),
  (".jxs", "image/jxs"),
  (".gif", "image/gif"),
  (".webp", "image/webp"),
  (".exe", "application/vnd.microsoft.portable-executable"),
  (".so", "application/x-sharedlib"),
  (".a", "application/x-archive"),
  (".deb", "application/vnd.debian.binary-package"),
  (".tar", "application/x-tar"),
  (".xar", "application/x-xar"),
  (".bz2", "application/x-bzip2"),
  (".fits", "application/fits"),
  (".tiff", "image/tiff"),
  (".bmp", "image/bmp"),
  (".ico", "image/x-icon"),
  (".mp3", "audio/mpeg"),
  (".flac", "audio/flac"),
  (".midi", "audio/midi"),
  (".ape", "audio/ape"),
  (".mpc", "audio/musepack"),
  (".amr", "audio/amr"),
  (".wav", "audio/wav"),
  (".aiff", "audio/aiff"),
  (".au", "audio/basic"),
  (".mpeg", "video/mpeg"),
  (".mov", "video/quicktime"),
  (".mp4", "video/mp4"),
  (".avif", "image/avif"),
  (".3gp", "video/3gpp"),
  (".3g2", "video/3gpp2"),
  (".mqv", "video/quicktime"),
  (".m4a", "audio/x-m4a"),
  (".m4v", "video/x-m4v"),
  (".heic", "image/heic"),
  (".heif", "image/heif"),
  (".mj2", "video/mj2"),
  (".dvb", "video/vnd.dvb.file"),
  (".webm", "video/webm"),
  (".avi", "video/x-msvideo"),
  (".flv", "video/x-flv"),
  (".mkv", "video/x-matroska"),
  (".asf", "video/x-ms-asf"),
  (".aac", "audio/aac"),
  (".voc", "audio/x-unknown"),
  (".m3u", "application/vnd.apple.mpegurl"),
  (".rmvb", "application/vnd.rn-realmedia-vbr"),
  (".gz", "application/gzip"),
  (".class", "application/x-java-applet"),
  (".swf", "application/x-shockwave-flash"),
  (".crx", "application/x-chrome-extension"),
  (".ttf", "font/ttf"),
  (".woff", "font/woff"),
  (".woff2", "font/woff2"),
  (".otf", "font/otf"),
  (".ttc", "font/collection"),
  (".eot", "application/vnd.ms-fontobject"),
  (".wasm", "application/wasm"),
  (".shx", "application/vnd.shx"),
  (".shp", "application/vnd.shp"),
  (".dbf", "application/x-dbf"),
  (".dcm", "application/dicom"),
  (".rar", "application/x-rar-compressed"),
  (".djvu", "image/vnd.djvu"),
  (".mobi", "application/x-mobipocket-ebook"),
  (".lit", "application/x-ms-reader"),
  (".bpg", "image/bpg"),
  (".cbor", "application/cbor"),
  (".sqlite", "application/vnd.sqlite3"),
  (".dwg", "image/vnd.dwg"),
  (".nes", "application/vnd.nintendo.snes.rom"),
  (".lnk", "application/x-ms-shortcut"),
  (".macho", "application/x-mach-binary"),
  (".qcp", "audio/qcelp"),
  (".icns", "image/x-icns"),
  (".hdr", "image/vnd.radiance"),
  (".mrc", "application/marc"),
  (".mdb", "application/x-msaccess"),
  (".accdb", "application/x-msaccess"),
  (".zst", "application/zstd"),
  (".cab", "application/vnd.ms-cab-compressed"),
  (".rpm", "application/x-rpm"),
  (".xz", "application/x-xz"),
  (".lz", "application/lzip"),
  (".torrent", "application/x-bittorrent"),
  (".cpio", "application/x-cpio"),
  (".xcf", "image/x-xcf"),
  (".pat", "image/x-gimp-pat"),
  (".gbr", "image/x-gimp-gbr"),
  (".glb", "model/gltf-binary"),
  (".jxr", "image/jxr"),
  (".parquet", "application/vnd.apache.parquet"),
  (".txt", "text/plain"),
  (".html", "text/html"),
  (".svg", "image/svg+xml"),
  (".xml", "text/xml"),
  (".rss", "application/rss+xml"),
  (".atom", "application/atom+xml"),
  (".x3d", "model/x3d+xml"),
  (".kml", "application/vnd.google-earth.kml+xml"),
  (".xlf", "application/x-xliff+xml"),
  (".dae", "model/vnd.collada+xml"),
  (".gml", "application/gml+xml"),
  (".gpx", "application/gpx+xml"),
  (".tcx", "application/vnd.garmin.tcx+xml"),
  (".amf", "application/x-amf"),
  (".3mf", "application/vnd.ms-package.3dmanufacturing-3dmodel+xml"),
  (".xfdf", "application/vnd.adobe.xfdf"),
  (".owl", "application/owl+xml"),
  (".php", "text/x-php"),
  (".js", "text/javascript"),
  (".lua", "text/x-lua"),
  (".pl", "text/x-perl"),
  (".py", "text/x-python"),
  (".json", "application/json"),
  (".geojson", "application/geo+json"),
  (".har", "application/json"),
  (".ndjson", "application/x-ndjson"),
  (".rtf", "text/rtf"),
  (".srt", "application/x-subrip"),
  (".tcl", "text/x-tcl"),
  (".csv", "text/csv"),
  (".tsv", "text/tab-separated-values"),
  (".vcf", "text/vcard"),
  (".ics", "text/calendar"),
  (".warc", "application/warc"),
  (".vtt", "text/vtt"),
  (".pbm", "image/x-portable-bitmap"),
  (".pgm", "image/x-portable-graymap"),
  (".ppm", "image/x-portable-pixmap"),
  (".eml", "message/rfc822"),
  (".jpeg", "image/jpeg"),
  (".tif", "image/tiff"),
  (".mid", "audio/midi"),
  (".htm", "text/html"),
  (".css", "text/css"),
  (".mjs", "text/javascript"),
  (".md", "text/markdown"),
  (".yaml", "application/yaml"),
  (".yml", "application/yaml"),
  (".toml", "application/toml"),
  (".webmanifest", "application/manifest+json"),
  (".map", "application/json"),
  (".xhtml", "application/xhtml+xml"),
  (".jsonld", "application/ld+json"),
  (".svgz", "image/svg+xml"),
  (".bin", "application/octet-stream"),
  (".dat", "application/octet-stream"),
  (".opus", "audio/ogg"),
  (".weba", "audio/webm")
]

proc normalizeExt(ext: string): string =
  var e = ext.strip().toLowerAscii
  if e.len == 0:
    return ""
  if e[0] != '.':
    let dot = e.rfind('.')
    if dot >= 0:
      e = e[dot .. ^1]
    else:
      e = "." & e
  e

proc lookupExt(ext: string): tuple[found: bool, mime: string] =
  for (k, v) in MimeTable:
    if k == ext:
      return (true, v)
  (false, "")

proc mimeFromExt*(ext: string): string =
  ## Maps a file extension (with or without leading dot, case-insensitive)
  ## to a MIME type. Unknown extensions return DefaultMime.
  let e = normalizeExt(ext)
  if e.len == 0:
    return DefaultMime
  let r = lookupExt(e)
  if r.found:
    return r.mime
  DefaultMime

proc startsWithBytes(content, sig: string): bool =
  if content.len < sig.len:
    return false
  for i in 0 ..< sig.len:
    if content[i] != sig[i]:
      return false
  true

proc headerChunk(content: string, maxLen = 64): string =
  let n = min(content.len, maxLen)
  if n <= 0: "" else: content[0 ..< n]

proc looksLikeSvg(content: string): bool =
  if content.len == 0:
    return false
  var start = 0
  if content.len >= 3 and ord(content[0]) == 0xEF and
     ord(content[1]) == 0xBB and ord(content[2]) == 0xBF:
    start = 3
  while start < content.len and content[start] in {' ', '\t', '\r', '\n'}:
    inc start
  if start >= content.len:
    return false
  let n = min(content.len, start + 4096)
  let head = content[start ..< n].toLowerAscii
  if head.startsWith("<svg"):
    return true
  if head.startsWith("<?xml") or head.startsWith("<!doctype svg") or
     head.startsWith("<!--"):
    return head.contains("<svg")
  false

proc looksLikeJson(content: string): bool =
  let s = content.strip()
  if s.len == 0:
    return false
  if s[0] != '{' and s[0] != '[':
    return false
  try:
    discard parseJson(s)
    true
  except CatchableError:
    false

proc looksLikeText(content: string): bool =
  if content.len == 0:
    return false
  if validateUtf8(content) != -1:
    return false
  for c in content:
    let b = ord(c)
    if b == 0:
      return false
    if b < 0x20 and c notin {'\t', '\n', '\r', '\f', '\b'}:
      return false
    if b == 0x7F:
      return false
  true

proc detectMime*(content: string, filename = ""): string =
  ## Detects the MIME type of content from magic bytes first, then from the
  ## filename extension, falling back to text/plain for textual content and
  ## application/octet-stream otherwise.
  if content.len > 0:
    # Binary signatures.
    if startsWithBytes(content, "\x89PNG\r\n\x1a\n"):
      return "image/png"
    if startsWithBytes(content, "\xFF\xD8\xFF"):
      return "image/jpeg"
    if startsWithBytes(content, "GIF87a") or startsWithBytes(content, "GIF89a"):
      return "image/gif"
    if content.len >= 12 and startsWithBytes(content, "RIFF") and
       content[8 .. 11] == "WEBP":
      return "image/webp"
    if content.len >= 12 and startsWithBytes(content, "RIFF") and
       content[8 .. 11] == "WAVE":
      return "audio/wav"
    if startsWithBytes(content, "%PDF-"):
      return "application/pdf"
    if startsWithBytes(content, "PK\x03\x04") or
       startsWithBytes(content, "PK\x05\x06") or
       startsWithBytes(content, "PK\x07\x08"):
      return "application/zip"
    if startsWithBytes(content, "OggS"):
      let head = headerChunk(content, 64)
      if head.contains("theora") or head.contains("fishead"):
        return "video/ogg"
      if head.contains("vorbis") or head.contains("OpusHead") or
         head.contains("FLAC") or head.contains("Speex"):
        return "audio/ogg"
      return "application/ogg"
    if content.len >= 4 and ord(content[0]) == 0 and ord(content[1]) == 0 and
       ord(content[2]) == 1 and ord(content[3]) == 0:
      return "image/x-icon"
    if startsWithBytes(content, "BM"):
      return "image/bmp"
    if startsWithBytes(content, "ID3"):
      return "audio/mpeg"
    if content.len >= 2 and ord(content[0]) == 0xFF and
       (ord(content[1]) and 0xE0) == 0xE0:
      return "audio/mpeg"
    # ISO Base Media File Format (mp4/avif/heic).
    if (content.len >= 8 and content[4 .. 7] == "ftyp") or
       (content.len >= 4 and content[0 .. 3] == "ftyp"):
      let chunk = headerChunk(content, 96)
      var isHeic = false
      var isHeif = false
      for brand in ["heic", "heix", "hevc", "hevx", "heim", "heis"]:
        if chunk.contains(brand):
          isHeic = true
          break
      if not isHeic:
        for brand in ["heif", "mif1", "msf1"]:
          if chunk.contains(brand):
            isHeif = true
            break
      if isHeic or chunk.contains("avif") or chunk.contains("avis"):
        if chunk.contains("avif") or chunk.contains("avis"):
          return "image/avif"
        return "image/heic"
      if isHeif:
        return "image/heif"
      return "video/mp4"
    # EBML (webm / matroska).
    if startsWithBytes(content, "\x1A\x45\xDF\xA3"):
      let chunk = headerChunk(content, 96)
      if chunk.contains("matroska"):
        return "video/x-matroska"
      return "video/webm"
    # Text-based signatures.
    if looksLikeSvg(content):
      return "image/svg+xml"
    if looksLikeJson(content):
      return "application/json"

  if filename.len > 0:
    let slash = max(filename.rfind('/'), filename.rfind('\\'))
    let base = if slash >= 0: filename[slash + 1 .. ^1] else: filename
    let dot = base.rfind('.')
    if dot >= 0:
      let ext = base[dot .. ^1]
      let r = lookupExt(normalizeExt(ext))
      if r.found:
        return r.mime

  if looksLikeText(content):
    return "text/plain"
  DefaultMime
