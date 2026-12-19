import std/unittest

import coronet/tools/html2text

# The large document from html2text_test.go. The Go original mixes tabs and
# spaces for indentation; every inter-tag whitespace run collapses to a single
# space during conversion, so a spaces-only rendering is byte-identical in the
# converted output as long as the tag structure (and therefore the text-node
# boundaries) stays the same.
const bigHtml = """
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
    <meta http-equiv="Content-Type" content="text/html; charset=UTF-8" />
    <meta name="viewport" content="width=device-width,initial-scale=1" />
    <style>
        body {
            padding: 0;
        }
    </style>
</head>
<body>
    <!-- test html comment -->
    <style>
        body {
            padding: 0;
        }
    </style>
    <div class="wrapper">
        <div class="content">
            <p>Lorem ipsum</p>
            <p>Dolor sit amet</p>
            <p>
                <a href="a/b/c">Verify</a>
            </p>
            <br>
            <p>
                <a href="a/b/c"><strong>Verify2.1</strong> <strong>Verify2.2</strong></a>
            </p>
            <br>
            <br>
            <div>
                <div>
                    <div>
                        <ul>
                            <li>ul.test1</li>
                            <li>ul.test2</li>
                            <li>ul.test3</li>
                        </ul>
                        <ol>
                            <li>ol.test1</li>
                            <li>ol.test2</li>
                            <li>ol.test3</li>
                        </ol>
                    </div>
                </div>
            </div>
            <select>
                <option>Option 1</option>
                <option>Option 2</option>
            </select>
            <textarea>test</textarea>
            <input type="text" value="test" />
            <button>test</button>
            <p>
                Thanks,<br/>
                PocketBase team
            </p>
        </div>
    </div>
</body>
</html>
"""

# Expected value taken verbatim from html2text_test.go.
const bigExpected = "Lorem ipsum \r\nDolor sit amet \r\n[Verify](a/b/c)  \r\n" &
  "[Verify2.1 Verify2.2](a/b/c)  \r\n\r\n- ul.test1 \r\n- ul.test2 \r\n- ul.test3  \r\n" &
  "- ol.test1 \r\n- ol.test2 \r\n- ol.test3         \r\nThanks,\r\nPocketBase team"

suite "html2Text":
  # -------------------------------------------------------------------
  # scenarios ported 1:1 from tools/mailer/html2text_test.go
  # -------------------------------------------------------------------
  test "go scenarios":
    var scenarios: seq[tuple[html, expected: string]] = @[]
    scenarios.add ("", "")
    scenarios.add ("ab  c", "ab c")
    scenarios.add ("<!-- test html comment -->", "")
    scenarios.add ("<!-- test html comment -->   a   ", "a")
    scenarios.add ("<span>a</span>b<span>c</span>", "abc")
    scenarios.add ("""<a href="a/b/c">test</span>""", "[test](a/b/c)")
    scenarios.add ("""<a href="">test</span>""", "[test]")
    scenarios.add ("<span>a</span>  <span>b</span>", "a b")
    scenarios.add ("<span>a</span>   b   <span>c</span>", "a b c")
    scenarios.add ("<span>a</span>   b   <div>c</div>", "a b \r\nc")

    for i, s in scenarios:
      check html2Text(s.html) == s.expected

  test "go big document scenario":
    check html2Text(bigHtml) == bigExpected

  # -------------------------------------------------------------------
  # extra coverage for the ported tokenizer
  # -------------------------------------------------------------------
  test "nested divs and paragraphs":
    # adjacent tags have no text node in between, so no space is emitted
    check html2Text("<div><div>x</div><div>y</div></div>") == "x\r\ny"
    check html2Text("<p>a</p><p>b</p>") == "a\r\nb"
    # a text node between the tags does contribute its collapsed space
    check html2Text("<p>a</p> <p>b</p>") == "a \r\nb"

  test "unclosed tags are tolerated":
    check html2Text("<li>one<li>two") == "- one\r\n- two"
    check html2Text("<a href=\"z\">tail") == "[tail](z)"
    check html2Text("<a href=\"z\">") == "[LINK](z)"
    check html2Text("a < b") == "a < b"

  test "empty link body becomes LINK":
    check html2Text("""<a href="x">  </a>""") == "[LINK](x)"
    check html2Text("""<a href="x"></a>""") == "[LINK](x)"

  test "br inside link survives trimming only at the ends":
    check html2Text("""<a href="x">a<br>b</a>""") == "[a\r\nb](x)"

  test "multiple br produce multiple newlines":
    check html2Text("a<br><br>b") == "a\r\n\r\nb"

  test "void elements do not swallow following text":
    check html2Text("a<hr>b") == "a\r\nb"
    # img is in tagsToSkip: like the Go version, its node is never visited,
    # so not even a newline is emitted for it
    check html2Text("""a<img src="x">b""") == "ab"

  test "raw text elements are not parsed as markup":
    check html2Text("<style>a { color: red }</style>ok") == "ok"
    check html2Text("<script>if (a < b) { g(); }</script>ok") == "ok"
    check html2Text("<textarea><b>x</b></textarea>ok") == "ok"
    check html2Text(
        "<svg><style></style></svg>after") == "after"

  test "nested same-name skip tags end at the matching close tag":
    check html2Text("<object><object>inner</object>still skipped</object>out") ==
        "out"

  test "comments can contain markup without confusing the parser":
    check html2Text("a<!-- <div>x</div> -->b") == "ab"

  test "entities are decoded in text and attribute values":
    check html2Text("a &amp; b") == "a & b"
    check html2Text("&#72;i &#x69;") == "Hi i"
    check html2Text("a &unknown; b") == "a &unknown; b"
    check html2Text("&amp;") == "&"
    # non-breaking space is not collapsed by Go's \s regex
    check html2Text("x&nbsp;y") == "x\xc2\xa0y"
    check html2Text("""<a href="a?x=1&amp;y=2">l</a>""") == "[l](a?x=1&y=2)"

  test "nbsp-only documents trim to empty":
    check html2Text("&nbsp;") == ""

  test "uppercase tags and attributes are matched case-insensitively":
    check html2Text("""<A HREF="x">L</A>""") == "[L](x)"
    # the CRLF emitted for <br> at the very start is trimmed by the final
    # TrimSpace, exactly like the Go version
    check html2Text("<BR>a") == "a"

  test "inline tags never emit newlines":
    check html2Text("<b>a</b><i>b</i><em>c</em>") == "abc"

  test "li prefix inside link lands in the link buffer":
    # matches the Go version: "- " is written into the link builder and
    # survives the TrimSpace
    check html2Text("""<ul><a href="x"><li>t</li></a></ul>""") == "[- t](x)"
