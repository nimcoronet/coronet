## OpenAPI 3.1 document generator (Coronet extra, opt-in, additive).
##
## Describes the API of *this* app (collections, record schemas derived from
## `core/fields.nim`, enabled auth endpoints, API rules and the shared
## endpoints) so Swagger UI / Postman / code generators can consume it.
## Nothing here changes an existing PocketBase endpoint.
##
## `bindOpenApi` registers `GET /api/openapi.json` on the `/api` group. It is
## superuser-only by default and public when `app.store["coronet.openapi.public"]`
## is true (use `setOpenApiPublic`).

import std/[json, options, strutils, algorithm, tables]
import ../core/[types, fields, collections_db, request]

const
  OpenApiVersion* = "3.1.0"
  OpenApiPublicStoreKey* = "coronet.openapi.public"
  OpenApiAccessMiddlewareId* = "coronetOpenApiAccess"

# ---------------------------------------------------------------------------
# Public toggle

proc openApiPublic*(app: App): bool =
  ## True when the OpenAPI document is publicly served.
  if app.isNil or not app.store.hasKey(OpenApiPublicStoreKey):
    return false
  let v = app.store[OpenApiPublicStoreKey]
  if v.isNil: return false
  case v.kind
  of JBool: v.bval
  of JString: v.str.toLowerAscii in ["1", "true", "yes"]
  of JInt: v.getBiggestInt() != 0
  else: false

proc setOpenApiPublic*(app: App, value: bool) =
  ## Library users can call this (or set `app.store["coronet.openapi.public"]`)
  ## to make `GET /api/openapi.json` public without superuser auth.
  if app.isNil: return
  app.store[OpenApiPublicStoreKey] = newJBool(value)

# ---------------------------------------------------------------------------
# JSON helpers

proc jStr(s: string): JsonNode = newJString(s)
proc jInt(i: int): JsonNode = newJInt(BiggestInt(i))
proc jBool(b: bool): JsonNode = newJBool(b)

proc arr(vals: openArray[string]): JsonNode =
  result = newJArray()
  for v in vals:
    result.add newJString(v)

proc ruleNode(rule: Option[string]): JsonNode =
  if rule.isSome: newJString(rule.get) else: newJNull()

proc schemaRef(name: string): JsonNode =
  %*{"$ref": "#/components/schemas/" & name}

proc errorSchemaRef(): JsonNode = schemaRef("Error")

proc mediaContent(schema: JsonNode, contentType = "application/json"): JsonNode =
  result = newJObject()
  let ct = newJObject()
  ct["schema"] = schema
  result[contentType] = ct

proc makeResponse(description: string, schema: JsonNode = nil,
                  contentType = "application/json"): JsonNode =
  result = newJObject()
  result["description"] = jStr(description)
  if not schema.isNil:
    result["content"] = mediaContent(schema, contentType)

proc addErrorResponse(responses: JsonNode, status: int, description: string) =
  responses[$status] = makeResponse(description, errorSchemaRef())

proc pathParam(name, description: string): JsonNode =
  result = newJObject()
  result["name"] = jStr(name)
  result["in"] = jStr("path")
  result["required"] = jBool(true)
  result["description"] = jStr(description)
  result["schema"] = %*{"type": "string"}

proc queryParam(name, description: string, schema: JsonNode,
                required = false): JsonNode =
  result = newJObject()
  result["name"] = jStr(name)
  result["in"] = jStr("query")
  result["required"] = jBool(required)
  result["description"] = jStr(description)
  result["schema"] = schema

proc addParam(op: JsonNode, p: JsonNode) =
  if not op.hasKey("parameters"):
    op["parameters"] = newJArray()
  op["parameters"].add p

proc newOperation(tag, summary, description: string): JsonNode =
  result = newJObject()
  result["tags"] = arr([tag])
  result["summary"] = jStr(summary)
  result["description"] = jStr(description)
  result["responses"] = newJObject()

proc setSecurity(op: JsonNode) =
  var sec = newJArray()
  var req = newJObject()
  req["apiKey"] = newJArray()
  sec.add req
  op["security"] = sec

proc setRuleInfo(op: JsonNode, ruleName: string, rule: Option[string]) =
  ## Adds the machine-readable `x-coronet-rules` extension and a human
  ## sentence to the description (nil = superusers only, "" = public).
  if ruleName.len == 0: return
  var ext = newJObject()
  ext[ruleName] = ruleNode(rule)
  op["x-coronet-rules"] = ext
  var human: string
  if rule.isNone:
    human = "null = superuser only."
  elif rule.get.len == 0:
    human = "\"\" = public."
  else:
    human = "`" & rule.get & "`."
  var desc = op["description"].getStr("")
  if desc.len > 0: desc.add "\n\n"
  desc.add "API rule (" & ruleName & "): " & human
  op["description"] = jStr(desc)

proc addPath(paths: JsonNode, path, httpMethod: string, op: JsonNode) =
  if not paths.hasKey(path):
    paths[path] = newJObject()
  paths[path][httpMethod] = op

proc addSchema(schemas: JsonNode, name: string, schema: JsonNode) =
  schemas[name] = schema

# ---------------------------------------------------------------------------
# Field -> OpenAPI schema

proc fieldSchema(f: Field, multipart = false): JsonNode =
  ## Maps a collection field to an OpenAPI 3.1 schema. Uses the field class and
  ## helpers from `core/fields.nim` (no duplicated type logic).
  result = newJObject()
  let multiple = f.isMultiple()
  if f of TextField:
    result["type"] = jStr("string")
    let tf = TextField(f)
    if tf.min > 0: result["minLength"] = jInt(tf.min)
    if tf.max > 0: result["maxLength"] = jInt(tf.max)
  elif f of EditorField:
    result["type"] = jStr("string")
  elif f of EmailField:
    result["type"] = jStr("string")
    result["format"] = jStr("email")
  elif f of UrlField:
    result["type"] = jStr("string")
    result["format"] = jStr("uri")
  elif f of NumberField:
    result["type"] = jStr("number")
    let nf = NumberField(f)
    if nf.min.isSome: result["minimum"] = newJFloat(nf.min.get)
    if nf.max.isSome: result["maximum"] = newJFloat(nf.max.get)
    if nf.onlyInt: result["x-pocketbase-onlyInt"] = jBool(true)
  elif f of BoolField:
    result["type"] = jStr("boolean")
  elif f of DateField:
    result["type"] = jStr("string")
    result["format"] = jStr("date-time")
    result["x-pocketbase-format"] = jStr("2006-01-02 15:04:05.000Z")
  elif f of AutodateField:
    result["type"] = jStr("string")
    result["format"] = jStr("date-time")
    result["x-pocketbase-format"] = jStr("2006-01-02 15:04:05.000Z")
  elif f of SelectField:
    let sf = SelectField(f)
    var item = newJObject()
    item["type"] = jStr("string")
    if sf.values.len > 0:
      item["enum"] = arr(sf.values)
    if multiple:
      result["type"] = jStr("array")
      result["items"] = item
    else:
      result = item
  elif f of JsonField:
    # Any JSON value (OpenAPI 3.1: an empty schema accepts anything).
    result["description"] = jStr("Any JSON value.")
  elif f of FileField:
    if multipart:
      var item = %*{"type": "string", "format": "binary"}
      if multiple:
        result["type"] = jStr("array")
        result["items"] = item
      else:
        result = item
    else:
      if multiple:
        result["type"] = jStr("array")
        result["items"] = %*{"type": "string"}
      else:
        result["type"] = jStr("string")
  elif f of RelationField:
    if multiple:
      result["type"] = jStr("array")
      result["items"] = %*{"type": "string"}
    else:
      result["type"] = jStr("string")
    let rf = RelationField(f)
    if rf.collectionId.len > 0:
      result["x-relation-collection-id"] = jStr(rf.collectionId)
  elif f of PasswordField:
    result["type"] = jStr("string")
    result["format"] = jStr("password")
    result["writeOnly"] = jBool(true)
  elif f of GeoPointField:
    result["type"] = jStr("object")
    var props = newJObject()
    props["lon"] = %*{"type": "number"}
    props["lat"] = %*{"type": "number"}
    result["properties"] = props
    result["required"] = arr(["lon", "lat"])
  else:
    result["type"] = jStr("string")
    result["description"] = jStr("Field type " & f.typeName & ".")

proc withCommonProps(schema: JsonNode, f: Field, hiddenIncluded = true,
                     isRequest = false) =
  if schema.kind != JObject: return
  schema["description"] = jStr(
    (if f.help.len > 0: f.help else: f.typeName) &
    (if f.hidden and hiddenIncluded and not isRequest: " (hidden)" else: ""))
  schema["x-field-type"] = jStr(f.typeName)
  if f.required:
    schema["x-pocketbase-required"] = jBool(true)

proc readableField(f: Field): bool =
  ## Included in a response schema (hidden and password fields are not).
  if f.isNil: return false
  if f.hidden: return false
  if f of PasswordField: return false
  if f.name in ["collectionId", "collectionName", "expand", "tokenKey"]:
    return false
  true

proc writableField(f: Field): bool =
  ## Included in a request schema (hidden custom fields can be submitted;
  ## password is write-only; autodate/tokenKey/expand are read-only).
  if f.isNil: return false
  if f of AutodateField: return false
  if f.name in ["collectionId", "collectionName", "expand", "tokenKey",
                "created", "updated"]:
    return false
  if f.system and f.hidden and not (f of PasswordField):
    return false
  true

proc collectionHasFileField(c: Collection): bool =
  for f in c.fields:
    if not f.isNil and f of FileField:
      return true
  false

proc recordSchema(c: Collection): JsonNode =
  result = newJObject()
  result["type"] = jStr("object")
  var props = newJObject()
  props["id"] = %*{"type": "string"}
  props["collectionId"] = %*{"type": "string"}
  props["collectionName"] = %*{"type": "string"}
  for f in c.fields:
    if not f.isNil and readableField(f) and f.name notin ["id", "collectionId",
        "collectionName", "expand"]:
      var s = fieldSchema(f)
      withCommonProps(s, f)
      props[f.name] = s
  props["expand"] = %*{
    "type": "object",
    "additionalProperties": true,
    "description": "Expanded relation data (when ?expand is used)."
  }
  result["properties"] = props
  result["required"] = arr(["id", "collectionId", "collectionName"])

proc requestSchema(c: Collection, isCreate: bool): JsonNode =
  result = newJObject()
  result["type"] = jStr("object")
  var props = newJObject()
  props["id"] = %*{"type": "string", "description": "Optional custom record id."}
  for f in c.fields:
    if not f.isNil and writableField(f) and f.name != "id":
      var s = fieldSchema(f)
      withCommonProps(s, f, isRequest = true)
      props[f.name] = s
  result["properties"] = props
  var req = newJArray()
  if isCreate:
    for f in c.fields:
      if f.isNil or not writableField(f): continue
      if f.required and f.name notin ["id", "password", "passwordConfirm"]:
        req.add newJString(f.name)
  result["required"] = req

proc multipartSchema(c: Collection, isCreate: bool): JsonNode =
  result = newJObject()
  result["type"] = jStr("object")
  var props = newJObject()
  props["id"] = %*{"type": "string"}
  for f in c.fields:
    if f.isNil or not writableField(f) or f.name == "id": continue
    var s = fieldSchema(f, multipart = true)
    withCommonProps(s, f, isRequest = true)
    props[f.name] = s
  result["properties"] = props
  var req = newJArray()
  if isCreate:
    for f in c.fields:
      if f.isNil or not writableField(f): continue
      if f.required and f.name notin ["id", "password", "passwordConfirm"]:
        req.add newJString(f.name)
  result["required"] = req

proc requestBodyContent(schemas: JsonNode, c: Collection, isCreate: bool): JsonNode =
  result = newJObject()
  let schemaName = c.name & (if isCreate: "CreateRequest" else: "UpdateRequest")
  result["application/json"] = newJObject()
  result["application/json"]["schema"] = schemaRef(schemaName)
  if collectionHasFileField(c):
    let mp = newJObject()
    mp["schema"] = multipartSchema(c, isCreate)
    result["multipart/form-data"] = mp

proc setRequestBody(op: JsonNode, content: JsonNode) =
  let rb = newJObject()
  rb["required"] = jBool(true)
  rb["content"] = content
  op["requestBody"] = rb

proc setJsonRequestBody(op: JsonNode, schema: JsonNode) =
  let rb = newJObject()
  rb["required"] = jBool(true)
  rb["content"] = mediaContent(schema)
  op["requestBody"] = rb

proc listEnvelope(itemSchema: JsonNode): JsonNode =
  result = newJObject()
  result["type"] = jStr("object")
  var props = newJObject()
  props["page"] = %*{"type": "integer"}
  props["perPage"] = %*{"type": "integer"}
  props["totalItems"] = %*{"type": "integer"}
  props["totalPages"] = %*{"type": "integer"}
  var items = newJObject()
  items["type"] = jStr("array")
  items["items"] = itemSchema
  props["items"] = items
  result["properties"] = props
  result["required"] = arr(["page", "perPage", "totalItems", "totalPages", "items"])

proc listItemRef(c: Collection): JsonNode =
  schemaRef(c.name & "Record")

# ---------------------------------------------------------------------------
# Operations

proc addListOperations(paths: JsonNode, c: Collection) =
  let recPath = "/api/collections/" & c.name & "/records"
  let isView = c.isView
  let hasFile = collectionHasFileField(c)

  # list
  block:
    var op = newOperation("Records", "List " & c.name & " records",
      "List records in collection `" & c.name & "`.")
    addParam(op, queryParam("page", "Page number (default 1).",
      %*{"type": "integer", "default": 1}))
    addParam(op, queryParam("perPage", "Items per page (default 30, max 1000).",
      %*{"type": "integer", "default": 30, "maximum": 1000}))
    addParam(op, queryParam("sort", "Comma-separated sort fields, prefix with `-` for descending.",
      %*{"type": "string"}))
    addParam(op, queryParam("filter", "PocketBase filter expression.",
      %*{"type": "string"}))
    addParam(op, queryParam("expand", "Comma-separated relation fields to expand.",
      %*{"type": "string"}))
    addParam(op, queryParam("fields", "Comma-separated response fields picker.",
      %*{"type": "string"}))
    addParam(op, queryParam("skipTotal", "Skip the total count (totalItems/totalPages = -1).",
      %*{"type": "boolean", "default": false}))
    op["responses"]["200"] = makeResponse("Paginated list of records.",
      listEnvelope(listItemRef(c)))
    addErrorResponse(op["responses"], 400, "Invalid query parameters.")
    addErrorResponse(op["responses"], 401, "Unauthorized.")
    addErrorResponse(op["responses"], 403, "Forbidden by the list rule.")
    setRuleInfo(op, "listRule", c.listRule)
    addPath(paths, recPath, "get", op)

  # view
  block:
    let viewPath = recPath & "/{id}"
    var op = newOperation("Records", "View a " & c.name & " record",
      "View a single record in collection `" & c.name & "`.")
    addParam(op, pathParam("id", "Record id."))
    addParam(op, queryParam("expand", "Comma-separated relation fields to expand.",
      %*{"type": "string"}))
    addParam(op, queryParam("fields", "Comma-separated response fields picker.",
      %*{"type": "string"}))
    op["responses"]["200"] = makeResponse("The record.",
      schemaRef(c.name & "Record"))
    addErrorResponse(op["responses"], 401, "Unauthorized.")
    addErrorResponse(op["responses"], 403, "Forbidden by the view rule.")
    addErrorResponse(op["responses"], 404, "Record or collection not found.")
    setRuleInfo(op, "viewRule", c.viewRule)
    addPath(paths, viewPath, "get", op)

  if not isView:
    # create
    block:
      var op = newOperation("Records", "Create a " & c.name & " record",
        "Create a record in collection `" & c.name & "`.")
      setRequestBody(op, requestBodyContent(nil, c, true))
      op["responses"]["200"] = makeResponse("The created record.",
        schemaRef(c.name & "Record"))
      addErrorResponse(op["responses"], 400, "Validation error.")
      addErrorResponse(op["responses"], 401, "Unauthorized.")
      addErrorResponse(op["responses"], 403, "Forbidden by the create rule.")
      setRuleInfo(op, "createRule", c.createRule)
      addPath(paths, recPath, "post", op)

    # update
    block:
      let updatePath = recPath & "/{id}"
      var op = newOperation("Records", "Update a " & c.name & " record",
        "Partially update a record in collection `" & c.name & "`.")
      addParam(op, pathParam("id", "Record id."))
      addParam(op, queryParam("expand", "Comma-separated relation fields to expand.",
        %*{"type": "string"}))
      addParam(op, queryParam("fields", "Comma-separated response fields picker.",
        %*{"type": "string"}))
      setRequestBody(op, requestBodyContent(nil, c, false))
      op["responses"]["200"] = makeResponse("The updated record.",
        schemaRef(c.name & "Record"))
      addErrorResponse(op["responses"], 400, "Validation error.")
      addErrorResponse(op["responses"], 401, "Unauthorized.")
      addErrorResponse(op["responses"], 403, "Forbidden by the update rule.")
      addErrorResponse(op["responses"], 404, "Record or collection not found.")
      setRuleInfo(op, "updateRule", c.updateRule)
      addPath(paths, updatePath, "patch", op)

    # delete
    block:
      let deletePath = recPath & "/{id}"
      var op = newOperation("Records", "Delete a " & c.name & " record",
        "Delete a record in collection `" & c.name & "`.")
      addParam(op, pathParam("id", "Record id."))
      op["responses"]["204"] = makeResponse("No Content.")
      addErrorResponse(op["responses"], 400, "Delete failed.")
      addErrorResponse(op["responses"], 401, "Unauthorized.")
      addErrorResponse(op["responses"], 403, "Forbidden by the delete rule.")
      addErrorResponse(op["responses"], 404, "Record or collection not found.")
      setRuleInfo(op, "deleteRule", c.deleteRule)
      addPath(paths, deletePath, "delete", op)

proc authBool(c: Collection, section, key: string, default: bool): bool =
  if c.authOptions.isNil or c.authOptions.kind != JObject: return default
  let sec = c.authOptions.getOrDefault(section)
  if sec.isNil or sec.kind != JObject: return default
  let v = sec.getOrDefault(key)
  if v.isNil or v.kind != JBool: return default
  v.bval

proc identityFieldsOf(c: Collection): seq[string] =
  result = @["email"]
  if c.authOptions.isNil or c.authOptions.kind != JObject: return
  let pa = c.authOptions.getOrDefault("passwordAuth")
  if pa.isNil or pa.kind != JObject: return
  let arrNode = pa.getOrDefault("identityFields")
  if arrNode.isNil or arrNode.kind != JArray: return
  var vals: seq[string]
  for item in arrNode.elems:
    if item.kind == JString: vals.add item.str
  if vals.len > 0 or pa.hasKey("identityFields"):
    result = vals

proc anonymousEnabled(app: App, c: Collection): bool =
  if app.isNil or c.isNil or app.anonymousAuth.len == 0: return false
  app.anonymousAuth.hasKey(c.name) or (c.id.len > 0 and app.anonymousAuth.hasKey(c.id))

proc addAuthOperations(app: App, paths, schemas: JsonNode, c: Collection) =
  let base = "/api/collections/" & c.name
  let recRef = schemaRef(c.name & "Record")
  let authRespName = c.name & "AuthResponse"
  let authRespRef = schemaRef(authRespName)
  let isSuper = c.isSuperusers

  # AuthResponse component
  block:
    var s = newJObject()
    s["type"] = jStr("object")
    var props = newJObject()
    props["token"] = %*{"type": "string"}
    props["record"] = recRef
    s["properties"] = props
    s["required"] = arr(["token", "record"])
    addSchema(schemas, authRespName, s)

  proc addAuthRule(op: JsonNode) =
    setRuleInfo(op, "authRule", c.authRule)

  # auth-methods
  block:
    var op = newOperation("Auth", "List authentication methods",
      "Returns the auth methods enabled for collection `" & c.name & "`.")
    op["responses"]["200"] = makeResponse("Enabled auth methods.",
      schemaRef("AuthMethods"))
    addErrorResponse(op["responses"], 404, "Auth collection not found.")
    addPath(paths, base & "/auth-methods", "get", op)

  let pwEnabled = authBool(c, "passwordAuth", "enabled", true)
  let otpEnabled = authBool(c, "otp", "enabled", false)
  let oauth2Enabled = authBool(c, "oauth2", "enabled", false)

  # auth-with-password
  if pwEnabled:
    block:
      let identities = identityFieldsOf(c)
      var op = newOperation("Auth", "Authenticate with password",
        "Authenticate a record in `" & c.name & "` using its password. " &
        "Identity fields: " & identities.join(", ") & ".")
      var req = newJObject()
      var props = newJObject()
      props["identity"] = %*{
        "type": "string",
        "description": "Identity value (one of: " & identities.join(", ") & ")."
      }
      props["password"] = %*{"type": "string", "format": "password"}
      var idField = %*{"type": "string",
        "description": "Explicit identity field to use."}
      if identities.len > 0:
        idField["enum"] = arr(identities)
      props["identityField"] = idField
      req["type"] = jStr("object")
      req["properties"] = props
      req["required"] = arr(["identity", "password"])
      setJsonRequestBody(op, req)
      op["x-identity-fields"] = arr(identities)
      op["responses"]["200"] = makeResponse("Auth token and record.", authRespRef)
      addErrorResponse(op["responses"], 400, "Failed to authenticate.")
      addErrorResponse(op["responses"], 401, "MFA is required (response is {\"mfaId\": ...}).")
      addErrorResponse(op["responses"], 403, "Password auth disabled or auth rule failed.")
      addAuthRule(op)
      addPath(paths, base & "/auth-with-password", "post", op)

  # auth-refresh
  block:
    var op = newOperation("Auth", "Refresh auth token",
      "Refresh the auth token of the currently authenticated record in `" & c.name & "`.")
    setSecurity(op)
    op["responses"]["200"] = makeResponse("Refreshed auth token and record.", authRespRef)
    addErrorResponse(op["responses"], 401, "Missing or invalid auth token.")
    addErrorResponse(op["responses"], 403, "Auth rule failed or token belongs to another collection.")
    addAuthRule(op)
    addPath(paths, base & "/auth-refresh", "post", op)

  # OTP
  if otpEnabled:
    block:
      var op = newOperation("Auth", "Request OTP",
        "Send a one-time password email for collection `" & c.name & "`.")
      let req = %*{
        "type": "object",
        "properties": {"email": {"type": "string", "format": "email"}},
        "required": ["email"]
      }
      setJsonRequestBody(op, req)
      op["responses"]["200"] = makeResponse("OTP request id.",
        %*{"type": "object", "properties": {"otpId": {"type": "string"}},
           "required": ["otpId"]})
      addErrorResponse(op["responses"], 400, "Validation error.")
      addErrorResponse(op["responses"], 403, "OTP authentication is disabled.")
      addPath(paths, base & "/request-otp", "post", op)
    block:
      var op = newOperation("Auth", "Authenticate with OTP",
        "Authenticate a record in `" & c.name & "` with an OTP id and code.")
      let req = %*{
        "type": "object",
        "properties": {
          "otpId": {"type": "string"},
          "password": {"type": "string"}
        },
        "required": ["otpId", "password"]
      }
      setJsonRequestBody(op, req)
      op["responses"]["200"] = makeResponse("Auth token and record.", authRespRef)
      addErrorResponse(op["responses"], 400, "Invalid or expired OTP.")
      addErrorResponse(op["responses"], 401, "MFA is required.")
      addErrorResponse(op["responses"], 403, "OTP authentication is disabled.")
      addErrorResponse(op["responses"], 429, "Too many attempts.")
      addAuthRule(op)
      addPath(paths, base & "/auth-with-otp", "post", op)

  # OAuth2
  if oauth2Enabled:
    block:
      var op = newOperation("Auth", "Authenticate with OAuth2",
        "Complete an OAuth2 login for collection `" & c.name & "` with a provider code.")
      let req = %*{
        "type": "object",
        "properties": {
          "provider": {"type": "string"},
          "code": {"type": "string"},
          "codeVerifier": {"type": "string"},
          "redirectURL": {"type": "string"},
          "createData": {"type": "object", "additionalProperties": true}
        },
        "required": ["provider", "code"]
      }
      setJsonRequestBody(op, req)
      op["responses"]["200"] = makeResponse("Auth token, record and OAuth2 meta.", authRespRef)
      addErrorResponse(op["responses"], 400, "Failed to fetch OAuth2 token/user.")
      addErrorResponse(op["responses"], 401, "MFA is required.")
      addErrorResponse(op["responses"], 403, "OAuth2 authentication is disabled.")
      addAuthRule(op)
      addPath(paths, base & "/auth-with-oauth2", "post", op)

  # password reset
  if pwEnabled:
    block:
      var op = newOperation("Auth", "Request password reset",
        "Send a password reset email for collection `" & c.name & "`.")
      setJsonRequestBody(op, %*{
        "type": "object",
        "properties": {"email": {"type": "string", "format": "email"}},
        "required": ["email"]
      })
      op["responses"]["204"] = makeResponse("No Content.")
      addErrorResponse(op["responses"], 400, "Password auth is disabled or validation failed.")
      addPath(paths, base & "/request-password-reset", "post", op)
    block:
      var op = newOperation("Auth", "Confirm password reset",
        "Reset a password in `" & c.name & "` using a password-reset token.")
      setJsonRequestBody(op, %*{
        "type": "object",
        "properties": {
          "token": {"type": "string"},
          "password": {"type": "string", "format": "password"},
          "passwordConfirm": {"type": "string", "format": "password"}
        },
        "required": ["token", "password", "passwordConfirm"]
      })
      op["responses"]["204"] = makeResponse("No Content.")
      addErrorResponse(op["responses"], 400, "Validation error or invalid token.")
      addPath(paths, base & "/confirm-password-reset", "post", op)

  # verification and email change are not available for _superusers
  if not isSuper:
    block:
      var op = newOperation("Auth", "Request verification email",
        "Send a verification email for collection `" & c.name & "`.")
      setJsonRequestBody(op, %*{
        "type": "object",
        "properties": {"email": {"type": "string", "format": "email"}},
        "required": ["email"]
      })
      op["responses"]["204"] = makeResponse("No Content.")
      addErrorResponse(op["responses"], 400, "Validation error.")
      addPath(paths, base & "/request-verification", "post", op)
    block:
      var op = newOperation("Auth", "Confirm verification",
        "Verify the email address of a record in `" & c.name & "`.")
      setJsonRequestBody(op, %*{
        "type": "object",
        "properties": {"token": {"type": "string"}},
        "required": ["token"]
      })
      op["responses"]["204"] = makeResponse("No Content.")
      addErrorResponse(op["responses"], 400, "Invalid or expired token.")
      addPath(paths, base & "/confirm-verification", "post", op)
    block:
      var op = newOperation("Auth", "Request email change",
        "Request an email change for the authenticated record in `" & c.name & "`.")
      setSecurity(op)
      setJsonRequestBody(op, %*{
        "type": "object",
        "properties": {"newEmail": {"type": "string", "format": "email"}},
        "required": ["newEmail"]
      })
      op["responses"]["204"] = makeResponse("No Content.")
      addErrorResponse(op["responses"], 400, "Validation error.")
      addErrorResponse(op["responses"], 401, "Unauthorized.")
      addErrorResponse(op["responses"], 403, "Wrong collection.")
      addPath(paths, base & "/request-email-change", "post", op)
    block:
      var op = newOperation("Auth", "Confirm email change",
        "Confirm an email change for a record in `" & c.name & "`.")
      setJsonRequestBody(op, %*{
        "type": "object",
        "properties": {
          "token": {"type": "string"},
          "password": {"type": "string", "format": "password"}
        },
        "required": ["token", "password"]
      })
      op["responses"]["204"] = makeResponse("No Content.")
      addErrorResponse(op["responses"], 400, "Invalid token or password.")
      addPath(paths, base & "/confirm-email-change", "post", op)

  # superuser impersonation of records in this auth collection
  block:
    var op = newOperation("Auth", "Impersonate a record",
      "Create a static auth token for a record in `" & c.name & "` (superuser only).")
    setSecurity(op)
    addParam(op, pathParam("id", "Target record id."))
    let req = %*{
      "type": "object",
      "properties": {"duration": {"type": "integer", "minimum": 0}}
    }
    let rb = newJObject()
    rb["required"] = jBool(false)
    rb["content"] = mediaContent(req)
    op["requestBody"] = rb
    op["responses"]["200"] = makeResponse("Impersonation auth token and record.", authRespRef)
    addErrorResponse(op["responses"], 400, "Validation error.")
    addErrorResponse(op["responses"], 401, "Unauthorized.")
    addErrorResponse(op["responses"], 403, "Superuser required.")
    addErrorResponse(op["responses"], 404, "Target record not found.")
    addAuthRule(op)
    addPath(paths, base & "/impersonate/{id}", "post", op)

  # Coronet anonymous auth extension
  if not isSuper and anonymousEnabled(app, c):
    block:
      var op = newOperation("Auth", "Anonymous sign-in (Coronet extension)",
        "Create an anonymous record in `" & c.name & "` and return a normal auth response.")
      op["responses"]["200"] = makeResponse("Auth token and anon record.", authRespRef)
      addErrorResponse(op["responses"], 403,
        "Anonymous auth is not enabled for this collection.")
      addAuthRule(op)
      addPath(paths, base & "/auth-anonymous", "post", op)
    block:
      var op = newOperation("Auth", "Upgrade anonymous record (Coronet extension)",
        "Upgrade an anonymous record in `" & c.name & "` to email/password credentials.")
      setSecurity(op)
      setJsonRequestBody(op, %*{
        "type": "object",
        "properties": {
          "email": {"type": "string", "format": "email"},
          "password": {"type": "string", "format": "password"},
          "passwordConfirm": {"type": "string", "format": "password"}
        },
        "required": ["email", "password", "passwordConfirm"]
      })
      op["responses"]["200"] = makeResponse("Auth token and upgraded record.", authRespRef)
      addErrorResponse(op["responses"], 400, "Validation error.")
      addErrorResponse(op["responses"], 401, "Unauthorized.")
      addErrorResponse(op["responses"], 403, "Not an anonymous record.")
      addAuthRule(op)
      addPath(paths, base & "/upgrade-anonymous", "post", op)

proc addSharedOperations(paths: JsonNode) =
  # health
  block:
    var op = newOperation("Health", "Health check",
      "Returns the API health status (extra fields for superusers).")
    op["responses"]["200"] = makeResponse("Health status.", %*{
      "type": "object",
      "properties": {
        "message": {"type": "string"},
        "code": {"type": "integer"},
        "data": {"type": "object", "additionalProperties": true}
      },
      "required": ["message", "code", "data"]
    })
    addPath(paths, "/api/health", "get", op)
    var headOp = op.copy()
    headOp["summary"] = jStr("Health check (HEAD)")
    addPath(paths, "/api/health", "head", headOp)

  # files
  block:
    var op = newOperation("Files", "Generate file token",
      "Create a short-lived file token for the authenticated record (used for protected files).")
    setSecurity(op)
    op["responses"]["200"] = makeResponse("File token.",
      %*{"type": "object", "properties": {"token": {"type": "string"}},
         "required": ["token"]})
    addErrorResponse(op["responses"], 401, "Unauthorized.")
    addPath(paths, "/api/files/token", "post", op)
  block:
    var op = newOperation("Files", "Download a file",
      "Download an uploaded file (optionally a thumbnail). Protected file fields require a `token` query parameter with a file token.")
    addParam(op, pathParam("collection", "Collection name or id."))
    addParam(op, pathParam("recordId", "Record id."))
    addParam(op, pathParam("filename", "Stored filename."))
    addParam(op, queryParam("token", "File token for protected files.",
      %*{"type": "string"}))
    addParam(op, queryParam("thumb", "Thumbnail size, e.g. 100x100.",
      %*{"type": "string"}))
    addParam(op, queryParam("download", "Force Content-Disposition attachment.",
      %*{"type": "boolean"}))
    op["responses"]["200"] = makeResponse("File content.",
      %*{"type": "string", "format": "binary"}, "application/octet-stream")
    op["responses"]["206"] = makeResponse("Partial content (Range).",
      %*{"type": "string", "format": "binary"}, "application/octet-stream")
    op["responses"]["304"] = makeResponse("Not Modified.")
    addErrorResponse(op["responses"], 404, "File not found or access denied.")
    addPath(paths, "/api/files/{collection}/{recordId}/{filename}", "get", op)

  # realtime (SSE)
  block:
    var op = newOperation("Realtime", "Connect to realtime (SSE)",
      "Open a Server-Sent Events stream. The server first sends a `PB_CONNECT` event with `{\"clientId\":...}`; then subscribe with POST /api/realtime.")
    op["responses"]["200"] = makeResponse(
      "SSE stream (text/event-stream). Frames have event/data/id fields.",
      %*{"type": "string"}, "text/event-stream")
    addPath(paths, "/api/realtime", "get", op)
  block:
    var op = newOperation("Realtime", "Set realtime subscriptions",
      "Replace the subscriptions and auth state of a realtime client.")
    setJsonRequestBody(op, %*{
      "type": "object",
      "properties": {
        "clientId": {"type": "string"},
        "subscriptions": {"type": "array", "items": {"type": "string"}}
      },
      "required": ["clientId", "subscriptions"]
    })
    op["responses"]["204"] = makeResponse("No Content.")
    addErrorResponse(op["responses"], 400, "Validation error.")
    addErrorResponse(op["responses"], 403, "Authorization mismatch.")
    addPath(paths, "/api/realtime", "post", op)

  # batch
  block:
    var op = newOperation("Batch", "Batch transaction",
      "Execute multiple record requests in a single transaction (enable with settings.batch.enabled).")
    setJsonRequestBody(op, %*{
      "type": "object",
      "properties": {
        "requests": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "method": {"type": "string"},
              "url": {"type": "string"},
              "body": {"type": "object", "additionalProperties": true},
              "headers": {"type": "object", "additionalProperties": {"type": "string"}}
            },
            "required": ["method", "url"]
          }
        }
      },
      "required": ["requests"]
    })
    op["responses"]["200"] = makeResponse("Sub-request results.", %*{
      "type": "array",
      "items": {
        "type": "object",
        "properties": {
          "status": {"type": "integer"},
          "body": {}
        },
        "required": ["status", "body"]
      }
    })
    addErrorResponse(op["responses"], 400, "Batch disabled or transaction failed.")
    addPath(paths, "/api/batch", "post", op)

  # openapi itself
  block:
    var op = newOperation("Meta", "OpenAPI document",
      "This OpenAPI 3.1 document. Superuser access by default; public when the app sets the coronet.openapi.public store flag.")
    setSecurity(op)
    op["responses"]["200"] = makeResponse("OpenAPI 3.1 JSON document.",
      %*{"type": "object", "additionalProperties": true})
    addErrorResponse(op["responses"], 401, "Unauthorized.")
    addErrorResponse(op["responses"], 403, "Superuser required.")
    addPath(paths, "/api/openapi.json", "get", op)

  # superuser-only administration endpoints (compact descriptions)
  proc superOp(tag, summary, desc: string, status = "200",
               schema: JsonNode = nil): JsonNode =
    result = newOperation(tag, summary,
      desc & " Superuser authorization required.")
    setSecurity(result)
    var sch = schema
    if sch.isNil:
      sch = %*{"type": "object", "additionalProperties": true}
    if status == "204":
      result["responses"]["204"] = makeResponse("No Content.")
    else:
      result["responses"][status] = makeResponse(summary, sch)
    addErrorResponse(result["responses"], 400, "Bad request.")
    addErrorResponse(result["responses"], 401, "Unauthorized.")
    addErrorResponse(result["responses"], 403, "Superuser required.")

  proc addSuper(path, httpMethod, tag, summary, desc: string,
                status = "200", schema: JsonNode = nil) =
    addPath(paths, path, httpMethod, superOp(tag, summary, desc, status, schema))

  let objSchema = %*{"type": "object", "additionalProperties": true}

  # collections
  addSuper("/api/collections", "get", "Collections", "List collections",
    "List collections (paginated search result).")
  block:
    var op = superOp("Collections", "Create collection", "Create a base, auth or view collection.")
    let rb = newJObject()
    rb["required"] = jBool(true)
    rb["content"] = mediaContent(objSchema)
    op["requestBody"] = rb
    op["responses"]["200"] = makeResponse("The created collection.", objSchema)
    addPath(paths, "/api/collections", "post", op)
  block:
    var op = superOp("Collections", "View collection", "View a collection by name or id.")
    addParam(op, pathParam("collection", "Collection name or id."))
    addPath(paths, "/api/collections/{collection}", "get", op)
  block:
    var op = superOp("Collections", "Update collection", "Update a collection.")
    addParam(op, pathParam("collection", "Collection name or id."))
    let rb = newJObject()
    rb["required"] = jBool(true)
    rb["content"] = mediaContent(objSchema)
    op["requestBody"] = rb
    addPath(paths, "/api/collections/{collection}", "patch", op)
  block:
    var op = superOp("Collections", "Delete collection", "Delete a collection.",
      "204")
    if op["responses"].hasKey("200"): op["responses"].delete("200")
    op["responses"]["204"] = makeResponse("No Content.")
    addParam(op, pathParam("collection", "Collection name or id."))
    addPath(paths, "/api/collections/{collection}", "delete", op)
  block:
    var op = superOp("Collections", "Truncate collection records",
      "Delete all records of a collection.", "204")
    if op["responses"].hasKey("200"): op["responses"].delete("200")
    op["responses"]["204"] = makeResponse("No Content.")
    addParam(op, pathParam("collection", "Collection name or id."))
    addPath(paths, "/api/collections/{collection}/truncate", "delete", op)
  block:
    var op = superOp("Collections", "Import collections",
      "Import a collections schema (optionally deleting missing collections).", "204")
    if op["responses"].hasKey("200"): op["responses"].delete("200")
    op["responses"]["204"] = makeResponse("No Content.")
    let rb = newJObject()
    rb["required"] = jBool(true)
    rb["content"] = mediaContent(objSchema)
    op["requestBody"] = rb
    addPath(paths, "/api/collections/import", "put", op)
  addSuper("/api/collections/meta/scaffolds", "get", "Collections",
    "List collection scaffolds", "Return the built-in collection scaffolds.",
    "200", %*{"type": "object", "additionalProperties": true})
  addSuper("/api/collections/meta/oauth2-providers", "get", "Collections",
    "List OAuth2 providers", "Return the supported OAuth2 provider definitions.",
    "200", %*{"type": "array", "items": objSchema})
  addSuper("/api/collections/meta/dry-run-view", "post", "Collections",
    "Dry-run a view query", "Validate a view collection query and infer its fields.",
    "200", objSchema)

  # settings
  addSuper("/api/settings", "get", "Settings", "Get settings", "Return the app settings.")
  block:
    var op = superOp("Settings", "Update settings", "Patch the app settings.")
    let rb = newJObject()
    rb["required"] = jBool(true)
    rb["content"] = mediaContent(objSchema)
    op["requestBody"] = rb
    op["responses"]["200"] = makeResponse("The updated settings.", objSchema)
    addPath(paths, "/api/settings", "patch", op)
  addSuper("/api/settings/test/s3", "post", "Settings", "Test S3 configuration",
    "Test the supplied S3 settings.", "204")
  addSuper("/api/settings/test/email", "post", "Settings", "Test email configuration",
    "Send a test email using the supplied settings.", "204")
  addSuper("/api/settings/apple/generate-client-secret", "post", "Settings",
    "Generate Sign in with Apple client secret",
    "Generate a client secret JWT from an Apple private key.",
    "200", %*{"type": "object", "properties": {"secret": {"type": "string"}},
              "required": ["secret"]})

  # logs
  addSuper("/api/logs", "get", "Logs", "List logs", "List API request logs (paginated).")
  addSuper("/api/logs", "delete", "Logs", "Truncate logs", "Delete all logs.", "204")
  addSuper("/api/logs/stats", "get", "Logs", "Log statistics",
    "Return hourly request statistics.", "200",
    %*{"type": "array", "items": objSchema})
  block:
    var op = superOp("Logs", "View log", "View a single log entry.")
    addParam(op, pathParam("id", "Log id."))
    addPath(paths, "/api/logs/{id}", "get", op)

  # backups
  addSuper("/api/backups", "get", "Backups", "List backups", "List backup files.",
    "200", %*{"type": "array", "items": objSchema})
  addSuper("/api/backups", "post", "Backups", "Create backup", "Create a new backup.", "204")
  addSuper("/api/backups/upload", "post", "Backups", "Upload backup",
    "Upload a backup zip file.", "204")
  block:
    var op = superOp("Backups", "Download backup", "Download a backup archive.")
    addParam(op, pathParam("key", "Backup file name."))
    op["responses"]["200"] = makeResponse("Backup zip archive.",
      %*{"type": "string", "format": "binary"}, "application/zip")
    addPath(paths, "/api/backups/{key}", "get", op)
  block:
    var op = superOp("Backups", "Delete backup", "Delete a backup archive.", "204")
    if op["responses"].hasKey("200"): op["responses"].delete("200")
    op["responses"]["204"] = makeResponse("No Content.")
    addParam(op, pathParam("key", "Backup file name."))
    addPath(paths, "/api/backups/{key}", "delete", op)
  block:
    var op = superOp("Backups", "Restore backup", "Restore from a backup archive and restart.",
      "204")
    if op["responses"].hasKey("200"): op["responses"].delete("200")
    op["responses"]["204"] = makeResponse("No Content.")
    addParam(op, pathParam("key", "Backup file name."))
    addPath(paths, "/api/backups/{key}/restore", "post", op)

  # crons
  addSuper("/api/crons", "get", "Crons", "List cron jobs", "List registered cron jobs.",
    "200", %*{"type": "array", "items": objSchema})
  block:
    var op = superOp("Crons", "Run cron job", "Run a registered cron job now.", "204")
    if op["responses"].hasKey("200"): op["responses"].delete("200")
    op["responses"]["204"] = makeResponse("No Content.")
    addParam(op, pathParam("id", "Cron job id."))
    addPath(paths, "/api/crons/{id}", "post", op)

  # SQL console
  block:
    var op = superOp("SQL", "Run SQL", "Execute a SQL statement in the SQL console.")
    let rb = newJObject()
    rb["required"] = jBool(true)
    rb["content"] = mediaContent(%*{
      "type": "object",
      "properties": {"query": {"type": "string"}},
      "required": ["query"]
    })
    op["requestBody"] = rb
    op["responses"]["200"] = makeResponse("Result rows as arrays of strings.", %*{
      "type": "array",
      "items": {"type": "array", "items": {"type": "string"}}
    })
    addPath(paths, "/api/sql", "post", op)

proc baseSchemas(): JsonNode =
  result = newJObject()
  result["Error"] = %*{
    "type": "object",
    "properties": {
      "status": {"type": "integer"},
      "message": {"type": "string"},
      "data": {"type": "object", "additionalProperties": true}
    },
    "required": ["status", "message", "data"]
  }
  result["AuthMethods"] = %*{
    "type": "object",
    "properties": {
      "password": {
        "type": "object",
        "properties": {
          "enabled": {"type": "boolean"},
          "identityFields": {"type": "array", "items": {"type": "string"}}
        }
      },
      "oauth2": {
        "type": "object",
        "properties": {
          "enabled": {"type": "boolean"},
          "providers": {"type": "array", "items": {"type": "object",
            "additionalProperties": true}}
        }
      },
      "mfa": {
        "type": "object",
        "properties": {"enabled": {"type": "boolean"}, "duration": {"type": "integer"}}
      },
      "otp": {
        "type": "object",
        "properties": {"enabled": {"type": "boolean"}, "duration": {"type": "integer"}}
      },
      "authProviders": {"type": "array", "items": {"type": "object",
        "additionalProperties": true}},
      "usernamePassword": {"type": "boolean"},
      "emailPassword": {"type": "boolean"}
    }
  }

# ---------------------------------------------------------------------------
# Document builder

proc buildOpenApi*(app: App, baseUrl = ""): JsonNode =
  ## Builds the OpenAPI 3.1 document describing this app's API.
  result = newJObject()
  result["openapi"] = jStr(OpenApiVersion)
  let appName = if app != nil and not app.settings.isNil:
    app.settings{"meta", "appName"}.getStr("")
  else: ""
  var info = newJObject()
  info["title"] = jStr((if appName.len > 0: appName & " API" else: "Coronet API"))
  info["version"] = jStr("1.0.0")
  info["description"] = jStr(
    "OpenAPI 3.1 document generated by Coronet for this app's API. " &
    "Coronet is wire-compatible with PocketBase's REST/realtime API.")
  result["info"] = info

  var servers = newJArray()
  var srv = newJObject()
  srv["url"] = jStr(if baseUrl.len > 0: baseUrl else: "/")
  servers.add srv
  result["servers"] = servers

  var paths = newJObject()
  var schemas = baseSchemas()

  var collections: seq[Collection]
  if app != nil:
    collections = app.allCollections()
  collections.sort(proc (a, b: Collection): int = cmp(a.name, b.name))

  for c in collections:
    if c.isNil: continue
    # Non-system collections get their record schemas (and possibly auth schemas).
    let includeSchemas = (not c.system) or c.isAuth
    if includeSchemas:
      addSchema(schemas, c.name & "Record", recordSchema(c))
      if not c.isView:
        addSchema(schemas, c.name & "CreateRequest", requestSchema(c, true))
        addSchema(schemas, c.name & "UpdateRequest", requestSchema(c, false))
    if not c.system:
      addListOperations(paths, c)
    if c.isAuth:
      addAuthOperations(app, paths, schemas, c)

  addSharedOperations(paths)

  result["paths"] = paths

  var components = newJObject()
  components["schemas"] = schemas
  components["securitySchemes"] = %*{
    "apiKey": {
      "type": "apiKey",
      "in": "header",
      "name": "Authorization",
      "description": "Record auth token (raw or prefixed with 'Bearer ')."
    }
  }
  result["components"] = components

# ---------------------------------------------------------------------------
# Route binding

proc serveOpenApiJson(e: RequestEvent) =
  var baseUrl = ""
  if not e.request.isNil and e.request.host.len > 0:
    let scheme = if e.request.scheme.len > 0: e.request.scheme else: "http"
    baseUrl = scheme & "://" & e.request.host
  e.json(200, buildOpenApi(e.app, baseUrl))

proc bindOpenApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers `GET /api/openapi.json` on the `/api` group.
  ## Superuser-only by default; public when `setOpenApiPublic(app, true)` (or
  ## `app.store["coronet.openapi.public"] = %true`) is set.
  let route = api.get("/openapi.json", serveOpenApiJson)
  route.bindMw(Middleware[RequestEvent](
    id: OpenApiAccessMiddlewareId,
    priority: 0,
    fn: proc (e: RequestEvent) =
      if openApiPublic(e.app):
        e.next()
        return
      if e.auth.isNil:
        raise unauthorizedError(
          "The request requires valid record authorization token.")
      if not e.auth.isSuperuser():
        raise forbiddenError(
          "The authorized record is not allowed to perform this action.")
      e.next()
  ))
  discard app
