import std/unittest

import nimbase/tools/mime

suite "mime":
  test "mimeFromExt table":
    check mimeFromExt(".png") == "image/png"
    check mimeFromExt(".jpg") == "image/jpeg"
    check mimeFromExt(".jpeg") == "image/jpeg"
    check mimeFromExt(".gif") == "image/gif"
    check mimeFromExt(".webp") == "image/webp"
    check mimeFromExt(".svg") == "image/svg+xml"
    check mimeFromExt(".pdf") == "application/pdf"
    check mimeFromExt(".zip") == "application/zip"
    check mimeFromExt(".mp4") == "video/mp4"
    check mimeFromExt(".webm") == "video/webm"
    check mimeFromExt(".mp3") == "audio/mpeg"
    check mimeFromExt(".wav") == "audio/wav"
    check mimeFromExt(".ogg") == "application/ogg"
    check mimeFromExt(".ico") == "image/x-icon"
    check mimeFromExt(".bmp") == "image/bmp"
    check mimeFromExt(".avif") == "image/avif"
    check mimeFromExt(".heic") == "image/heic"
    check mimeFromExt(".txt") == "text/plain"
    check mimeFromExt(".html") == "text/html"
    check mimeFromExt(".css") == "text/css"
    check mimeFromExt(".js") == "text/javascript"
    check mimeFromExt(".json") == "application/json"
    check mimeFromExt(".xml") == "text/xml"
    check mimeFromExt(".wasm") == "application/wasm"
    check mimeFromExt(".woff2") == "font/woff2"
    check mimeFromExt(".docx") == "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    check mimeFromExt(".xlsx") == "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    check mimeFromExt(".pptx") == "application/vnd.openxmlformats-officedocument.presentationml.presentation"
    check mimeFromExt(".csv") == "text/csv"
    check mimeFromExt(".tar") == "application/x-tar"
    check mimeFromExt(".7z") == "application/x-7z-compressed"
    check mimeFromExt(".rar") == "application/x-rar-compressed"

  test "mimeFromExt normalization":
    check mimeFromExt(".PNG") == "image/png"
    check mimeFromExt("PNG") == "image/png"
    check mimeFromExt("png") == "image/png"
    check mimeFromExt(" .JpEg ") == "image/jpeg"
    check mimeFromExt("") == "application/octet-stream"
    check mimeFromExt(".unknownext") == "application/octet-stream"

  test "detectMime magic bytes":
    check detectMime("\x89PNG\r\n\x1a\nrest") == "image/png"
    check detectMime("\xFF\xD8\xFF\xE0rest") == "image/jpeg"
    check detectMime("GIF89a...") == "image/gif"
    check detectMime("GIF87a...") == "image/gif"
    check detectMime("RIFF\x00\x00\x00\x00WEBPVP8 ") == "image/webp"
    check detectMime("RIFF\x00\x00\x00\x00WAVEfmt ") == "audio/wav"
    check detectMime("%PDF-1.7\n") == "application/pdf"
    check detectMime("PK\x03\x04rest") == "application/zip"
    check detectMime("\x00\x00\x00\x18ftypmp42rest") == "video/mp4"
    check detectMime("\x00\x00\x00\x18ftypavifrest") == "image/avif"
    check detectMime("\x00\x00\x00\x18ftypheicrest") == "image/heic"
    check detectMime("\x1A\x45\xDF\xA3rest-webm") == "video/webm"
    check detectMime("ID3\x04rest") == "audio/mpeg"
    check detectMime("\xFF\xFB\x90\x00rest") == "audio/mpeg"
    check detectMime("OggS\x00\x02rest") == "application/ogg"
    check detectMime("OggS\x00\x02\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01vorbis") == "audio/ogg"
    check detectMime("\x00\x00\x01\x00rest") == "image/x-icon"
    check detectMime("BMrest") == "image/bmp"

  test "detectMime svg and json":
    check detectMime("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>") == "image/svg+xml"
    check detectMime("  <?xml version=\"1.0\"?>\n<svg></svg>") == "image/svg+xml"
    check detectMime("{\"a\": 1}") == "application/json"
    check detectMime("[1, 2, 3]") == "application/json"
    check detectMime("{not json}", "file.txt") == "text/plain"

  test "detectMime extension fallback and text":
    check detectMime("hello world", "note.txt") == "text/plain"
    check detectMime("hello world", "page.html") == "text/html"
    check detectMime("plain text", "file.md") == "text/markdown"
    check detectMime("plain text", "dir/file.unknownext") == "text/plain"
    check detectMime("not a png", "picture.png") == "image/png"
    check detectMime("hello world") == "text/plain"
    check detectMime("héllo ✓") == "text/plain"
    check detectMime("") == "application/octet-stream"
    check detectMime("", "empty.txt") == "text/plain"
    check detectMime("hello", "file.bin") == "application/octet-stream"

  test "detectMime magic wins over extension":
    check detectMime("\x89PNG\r\n\x1a\nrest", "file.txt") == "image/png"
    check detectMime("%PDF-1.4", "file.png") == "application/pdf"
    check detectMime("{\"a\":1}", "file.txt") == "application/json"

  test "detectMime binary fallback":
    var bin = ""
    for i in 0 .. 255:
      bin.add(char(i))
    check detectMime(bin) == "application/octet-stream"
    check detectMime(bin, "unknown.xyz") == "application/octet-stream"
