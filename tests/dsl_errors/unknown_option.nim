import nimbase, nimbase/dsl

collection bad_unknown_option, base:
  title: text(nope = "x")
