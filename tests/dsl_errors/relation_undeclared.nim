import nimbase, nimbase/dsl

collection bad_relation, base:
  other: relation(missing_target)
