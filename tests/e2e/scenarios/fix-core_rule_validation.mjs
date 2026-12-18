export const name = 'fix-core_rule_validation';

export async function run(pb, ctx) {
  let n = 0;
  const createWithRule = (rule) =>
    ctx.capture(() =>
      pb.collections.create({
        name: `fixcore_rule_${++n}`,
        type: 'base',
        fields: [
          { name: 'title', type: 'text' },
          { name: 'n', type: 'number' },
        ],
        listRule: rule,
      }),
    );

  const cases = {
    unknownField: await createWithRule("missing = 'x'"),
    badRequestPath: await createWithRule("@request.nope = 'x'"),
    badRequestAuthField: await createWithRule("@request.auth.missing = 'x'"),
    badCollectionField: await createWithRule("@collection.fixcore_none.id = 'x'"),
    badCollectionIdField: await createWithRule("@collection.users.missing = 'x'"),
    badModifier: await createWithRule("title:foo = 'x'"),
    badEachModifier: await createWithRule("title:each = 'x'"),
    unknownFunction: await createWithRule("missingFn(title) = 'x'"),
    badArity: await createWithRule("geoDistance(1, 2) = 1"),
    nonRelationPath: await createWithRule("title.foo = 'x'"),
    validRequestRule: await createWithRule(
      "@request.auth.id != '' && @request.body.title:changed = false && @request.headers.x_test != ''",
    ),
    validFunctions: await createWithRule(
      "geoDistance(1, 2, 3, 4) < 10 && strftime('%Y', @now) != ''",
    ),
  };
  return cases;
}
