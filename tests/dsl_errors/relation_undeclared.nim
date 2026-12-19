import coronet, coronet/dsl

collection bad_relation, base:
  other: relation(missing_target)
