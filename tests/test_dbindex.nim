import std/unittest
import coronet/tools/dbindex

suite "dbindex":
  test "parse invalid":
    check parseIndex("invalid").indexName == ""
    check not parseIndex("invalid").isValid
    check parseIndex("create index on ()").indexName == ""
    check parseIndex("create index a.b.c on ()").indexName == ""

  test "parse simple":
    let idx = parseIndex("  create index indexname on tablename   (col1)  ")
    check idx.indexName == "indexname"
    check idx.tableName == "tablename"
    check idx.columns.len == 1
    check idx.columns[0].name == "col1"
    check not idx.unique
    check not idx.optional

    let idx2 = parseIndex("create index indexname on tablename(col1)")
    check idx2.indexName == "indexname"
    check idx2.columns.len == 1
    check idx2.columns[0].name == "col1"

  test "parse all fields":
    let raw = "CREATE UNIQUE INDEX IF NOT EXISTS \"schemaname\".[indexname] on 'tablename' (\n" &
      "\t\t\t\tcol0,\n" &
      "\t\t\t\t`col1`,\n" &
      "\t\t\t\tjson_extract(\"col2_multiline\",\n \"$.a\") asc,\n" &
      "\t\t\t\t\"col3\" collate NOCASE,\n" &
      "\t\t\t\t\"col4\" collate RTRIM desc\n" &
      "\t\t\t) where cast(test1 as \nint) = 1 and test2 != ''"
    let idx = parseIndex(raw)
    check idx.unique
    check idx.optional
    check idx.schemaName == "schemaname"
    check idx.indexName == "indexname"
    check idx.tableName == "tablename"
    check idx.columns.len == 5
    check idx.columns[0].name == "col0"
    check idx.columns[1].name == "col1"
    check idx.columns[2].name == "json_extract(\"col2_multiline\",\n \"$.a\")"
    check idx.columns[2].sort == "ASC"
    check idx.columns[3].name == "col3"
    check idx.columns[3].collate == "NOCASE"
    check idx.columns[4].name == "col4"
    check idx.columns[4].collate == "RTRIM"
    check idx.columns[4].sort == "DESC"
    check idx.where == "cast(test1 as \nint) = 1 and test2 != ''"

  test "isValid":
    check not Index().isValid
    check not Index(tableName: "table", columns: @[IndexColumn(name: "col")]).isValid
    check not Index(indexName: "index", columns: @[IndexColumn(name: "col")]).isValid
    check not Index(indexName: "index", tableName: "table").isValid
    check Index(indexName: "index", tableName: "table",
      columns: @[IndexColumn(name: "col")]).isValid
    check Index(optional: true, unique: true, schemaName: "schema",
      indexName: "index", tableName: "table",
      columns: @[IndexColumn(name: "col")],
      where: "test = 1 OR test = 2").isValid

  test "build":
    check Index().build == ""
    check Index(indexName: "index", tableName: "table",
      columns: @[IndexColumn(name: "col")]).build ==
      "CREATE INDEX `index` ON `table` (`col`)"
    let all = Index(optional: true, unique: true, schemaName: "schema",
      indexName: "index", tableName: "table",
      columns: @[
        IndexColumn(name: "col1", collate: "NOCASE", sort: "asc"),
        IndexColumn(name: "col2", sort: "desc"),
        IndexColumn(name: "json_extract(\"col3\", \"$.a\")", collate: "NOCASE")
      ],
      where: "test = 1 OR test = 2")
    check all.build ==
      "CREATE UNIQUE INDEX IF NOT EXISTS `schema`.`index` ON `table` (\n" &
      "  `col1` COLLATE NOCASE ASC,\n" &
      "  `col2` DESC,\n" &
      "  json_extract(\"col3\", \"$.a\") COLLATE NOCASE\n" &
      ") WHERE test = 1 OR test = 2"

  test "roundtrip preserves normalized form":
    let raw = "CREATE UNIQUE INDEX `idx_email_x` ON `users` (`email`) WHERE `email` != ''"
    check parseIndex(raw).build == raw

  test "find/has single column unique index":
    check not hasSingleColumnUniqueIndex(@[], "test")
    check not hasSingleColumnUniqueIndex(@["CREATE UNIQUE INDEX `i` ON `e` (`test`)"], "")
    check not hasSingleColumnUniqueIndex(@["CREATE UNIQUE INDEX `i` ON `e` (`test2`)"], "test")
    check not hasSingleColumnUniqueIndex(@["CREATE INDEX `i` ON `e` (`test`)"], "test")
    check hasSingleColumnUniqueIndex(@["CREATE UNIQUE INDEX `i` ON `e` (`test`)"], "test")
    check not hasSingleColumnUniqueIndex(@["CREATE UNIQUE INDEX `i` ON `e` (`test`, `test2`)"], "test")
    check hasSingleColumnUniqueIndex(@[
      "CREATE UNIQUE INDEX `i1` ON `e` (`test`, `test2`)",
      "CREATE UNIQUE INDEX `i2` ON `e` (`test`)"
    ], "test")
    check hasSingleColumnUniqueIndex(@["CREATE UNIQUE INDEX `i` ON `e` (`test`) where test != ''"], "test")
    let (found, ok) = findSingleColumnUniqueIndex(@["CREATE UNIQUE INDEX `i` ON `e` (`TeSt`)"], "test")
    check ok
    check found.columns[0].name == "TeSt"
