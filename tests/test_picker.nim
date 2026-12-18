import std/[json, unittest]
import nimbase/tools/picker

suite "picker":
  test "empty and missing fields":
    let data = parseJson("""{"a":1,"b":2,"c":"test"}""")
    check pickFields(data, "") == parseJson("""{"a":1,"b":2,"c":"test"}""")
    check pickFields(data, "missing") == parseJson("""{}""")

  test "non map data":
    check pickFields(parseJson(""""test""""), "a,b,test") == parseJson(""""test"""")
    check pickFields(parseJson("""["a","b","test"]"""), "a,test") == parseJson("""["a","b","test"]""")

  test "trim fields and existing/missing":
    let data = parseJson("""{"a":1,"b":2,"c":"test"}""")
    check pickFields(data, "a,  c  ,missing") == parseJson("""{"a":1,"c":"test"}""")

  test "slice of maps":
    let data = parseJson("""[{"a":11,"b":11,"c":"test1"},{"a":22,"b":22,"c":"test2"}]""")
    check pickFields(data, "a,  c  ,missing") == parseJson("""[{"a":11,"c":"test1"},{"a":22,"c":"test2"}]""")

  test "nested fields with mixed map and any slices":
    let data = parseJson("""
      {
        "a": 1,
        "b": 2,
        "c": "test",
        "anySlice": [
          {
            "A": [1, 2, 3],
            "B": ["1", "2", 3],
            "C": "test",
            "D": {"DA": 1, "DB": 2}
          },
          {"A": "test"}
        ],
        "mapSlice": [
          {
            "A": [1, 2, 3],
            "B": ["1", "2", 3],
            "C": "test",
            "D": [{"DA": 1}]
          },
          {
            "B": ["1", "2", 3],
            "D": [{"DA": 2}, {"DA": 3}, {"DB": 4}]
          }
        ],
        "fullMap": [
          {
            "A": [1, 2, 3],
            "B": ["1", "2", 3],
            "C": "test"
          },
          {
            "B": ["1", "2", 3],
            "D": [{"DA": 2}, {"DA": 3}]
          }
        ]
      }
    """)
    let expected = parseJson("""
      {
        "a": 1,
        "anySlice": [
          {"A": [1, 2, 3], "D": {"DA": 1, "DB": 2}},
          {"A": "test"}
        ],
        "c": "test",
        "fullMap": [
          {"A": [1, 2, 3], "B": ["1", "2", 3], "C": "test"},
          {"B": ["1", "2", 3], "D": [{"DA": 2}, {"DA": 3}]}
        ],
        "mapSlice": [
          {"C": "test", "D": [{"DA": 1}]},
          {"D": [{"DA": 2}, {"DA": 3}, {}]}
        ]
      }
    """)
    check pickFields(data, "a, c, anySlice.A, mapSlice.C, mapSlice.D.DA, anySlice.D,fullMap") == expected

  test "search result items":
    let data = parseJson("""
      {
        "page": 1,
        "perPage": 10,
        "totalItems": 20,
        "totalPages": 30,
        "items": [
          {"a": 11, "b": 11, "c": "test1"},
          {"a": 22, "b": 22, "c": "test2"}
        ]
      }
    """)
    check pickFields(data["items"], "a,c,missing") == parseJson("""
      [{"a":11,"c":"test1"},{"a":22,"c":"test2"}]
    """)
    check pickFields(data["items"], "*") == parseJson("""
      [{"a":11,"b":11,"c":"test1"},{"a":22,"b":22,"c":"test2"}]
    """)

  test "root wildcard":
    let data = parseJson("""
      {
        "page": 1,
        "items": [{"a": 11, "b": 11}],
        "totalItems": 20
      }
    """)
    check pickFields(data, "*") == data

  test "root wildcard with nested exception":
    let data = parseJson("""
      {"id":"123","title":"lorem","rel":{"id":"456","title":"rel_title"}}
    """)
    check pickFields(data, "*,rel.id") == parseJson("""
      {"id":"123","rel":{"id":"456"},"title":"lorem"}
    """)

  test "sub wildcard":
    let data = parseJson("""
      {
        "id": "123",
        "title": "lorem",
        "rel": {
          "id": "456",
          "title": "rel_title",
          "sub": {"id": "789", "title": "sub_title"}
        }
      }
    """)
    check pickFields(data, "id,rel.*") == parseJson("""
      {
        "id": "123",
        "rel": {
          "id": "456",
          "title": "rel_title",
          "sub": {"id": "789", "title": "sub_title"}
        }
      }
    """)

  test "sub wildcard with nested exception":
    let data = parseJson("""
      {
        "id": "123",
        "title": "lorem",
        "rel": {
          "id": "456",
          "title": "rel_title",
          "sub": {"id": "789", "title": "sub_title"}
        }
      }
    """)
    check pickFields(data, "id,rel.*,rel.sub.id") == parseJson("""
      {
        "id": "123",
        "rel": {
          "id": "456",
          "title": "rel_title",
          "sub": {"id": "789"}
        }
      }
    """)

  test "input is unchanged and result is a deep copy":
    var data = parseJson("""{"a":1,"b":{"c":2},"d":[{"e":3}]}""")
    let original = copy(data)
    var res = pickFields(data, "*")
    check data == original
    res["b"]["c"] = newJInt(99)
    res["d"][0]["e"] = newJInt(88)
    check data == original
    check data["b"]["c"].getInt == 2
    check data["d"][0]["e"].getInt == 3

  test "modifier errors":
    let data = parseJson("""{"a":1,"b":2,"c":"test"}""")
    expect ValueError:
      discard pickFields(data, "*:broken")
    expect ValueError:
      discard pickFields(data, "*:excerpt")
    expect ValueError:
      discard pickFields(data, "*:excerpt(something)")
    expect ValueError:
      discard pickFields(data, "*:excerpt(0)")
    expect ValueError:
      discard pickFields(data, "*:excerpt(-1)")
    expect ValueError:
      discard pickFields(data, "*:excerpt(12, false, something)")
    expect ValueError:
      discard pickFields(data, "a:excerpt(3")
    expect ValueError:
      discard pickFields(data, "\"a,b")

  test "valid excerpt modifier":
    let data = parseJson("""
      {
        "id": "123",
        "title": "lorem",
        "rel": {
          "id": "456",
          "title": "<p>rel_title</p>",
          "sub": {"id": "789", "title": "sub_title"}
        }
      }
    """)
    check pickFields(data, "*:excerpt(2),rel.title:excerpt(3, true)") == parseJson("""
      {"id":"12","rel":{"title":"rel..."},"title":"lo"}
    """)

  test "excerpt strips html":
    let html = " <script>var a = 123;</script>   <p>Hello</p><div id=\"test_id\">t   est<b>12\n\t3</b><span>456</span></div><span>word <b>7</b> 89<span>!<b>?</b><b> a </b><b>b </b>c</span>#<h1>title</h1>"
    const plainText = "Hello t est12 3456 word 7 89!? a b c# title"

    let data = %*{"v": html}
    check pickFields(data, "v:excerpt(2)")["v"].getStr == plainText[0 ..< 2]
    check pickFields(data, "v:excerpt(" & $plainText.len & ")")["v"].getStr == plainText
    check pickFields(data, "v:excerpt(" & $(plainText.len + 5) & ")")["v"].getStr == plainText

    check pickFields(data, "v:excerpt(2, t)")["v"].getStr == plainText[0 ..< 2] & "..."
    check pickFields(data, "v:excerpt(" & $plainText.len & ", t)")["v"].getStr == plainText
    check pickFields(data, "v:excerpt(" & $(plainText.len + 5) & ", t)")["v"].getStr == plainText
    check pickFields(data, "v:excerpt(2, something)")["v"].getStr == plainText[0 ..< 2]

  test "excerpt multibyte chars":
    let data = %*{"v": "аб\nв "}
    check pickFields(data, "v:excerpt(4, t)")["v"].getStr == "аб в"
    check pickFields(data, "v:excerpt(3, t)")["v"].getStr == "аб..."
    check pickFields(data, "v:excerpt(12, t)")["v"].getStr == "аб в"

  test "excerpt keeps non-string values":
    let data = parseJson("""{"a":1,"b":true,"c":[1,2],"d":null}""")
    check pickFields(data, "*:excerpt(2)") == data

  test "excerpt skips style and script":
    let data = %*{
      "a": "<style>.foo { color: red; }</style><p>one</p><script>alert(1)</script><span>two</span>",
      "b": "a<b>bold</b><i>italic</i> c",
      "c": "x<br>y"
    }
    check pickFields(data, "a:excerpt(100),b:excerpt(100),c:excerpt(100)") == %*{
      "a": "one two",
      "b": "abolditalic c",
      "c": "xy"
    }
