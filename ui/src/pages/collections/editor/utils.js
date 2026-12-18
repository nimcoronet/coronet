import { defaultAuthOptions } from './authDefaults.js'

let uiKeyCounter = 0

export function nextUiKey() {
  uiKeyCounter += 1
  return `f_${uiKeyCounter}`
}

export function deepClone(value) {
  if (value === undefined) return undefined
  return JSON.parse(JSON.stringify(value))
}

export function randomChars(length = 3) {
  const alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789'
  let out = ''
  for (let i = 0; i < length; i += 1) {
    out += alphabet[Math.floor(Math.random() * alphabet.length)]
  }
  return out
}

export function randomSecret(length = 50) {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
  let out = ''
  for (let i = 0; i < length; i += 1) {
    out += alphabet[Math.floor(Math.random() * alphabet.length)]
  }
  return out
}

const CYRILLIC_MAP = {
  а: 'a', б: 'b', в: 'v', г: 'g', д: 'd', е: 'e', ё: 'e', ж: 'zh', з: 'z', и: 'i',
  й: 'y', к: 'k', л: 'l', м: 'm', н: 'n', о: 'o', п: 'p', р: 'r', с: 's', т: 't',
  у: 'u', ф: 'f', х: 'kh', ц: 'ts', ч: 'ch', ш: 'sh', щ: 'shch', ъ: '', ы: 'y', ь: '',
  э: 'e', ю: 'yu', я: 'ya',
}

export function slugifyName(value) {
  let text = String(value ?? '')
  text = text.replace(/[\u0400-\u04ff]/gi, (ch) => {
    const lower = ch.toLowerCase()
    const mapped = CYRILLIC_MAP[lower] ?? ''
    return ch === lower ? mapped : mapped.charAt(0).toUpperCase() + mapped.slice(1)
  })
  text = text.normalize('NFKD').replace(/[\u0300-\u036f]/g, '')
  text = text.replace(/\s+/g, '_')
  text = text.replace(/[^A-Za-z0-9_]/g, '')
  return text
}

export function uniqueName(base, existing, separator = '') {
  const taken = new Set((existing || []).map((item) => String(item || '').toLowerCase()))
  let candidate = base || 'item'
  if (!taken.has(candidate.toLowerCase())) return candidate
  let counter = 2
  while (taken.has(`${candidate}${separator}${counter}`.toLowerCase())) {
    counter += 1
  }
  return `${candidate}${separator}${counter}`
}

export function uniqueFieldName(base, fields) {
  const names = (fields || []).map((f) => f?.name)
  return uniqueName(base, names)
}

const defaultTextIdField = {
  autogeneratePattern: '[a-z0-9]{15}',
  help: '',
  hidden: false,
  id: 'text3208210256',
  max: 15,
  min: 15,
  name: 'id',
  pattern: '^[a-z0-9]+$',
  presentable: false,
  primaryKey: true,
  required: true,
  system: true,
  type: 'text',
}

const defaultPasswordField = {
  cost: 0,
  help: '',
  hidden: true,
  id: 'password901924565',
  max: 0,
  min: 8,
  name: 'password',
  pattern: '',
  presentable: false,
  required: true,
  system: true,
  type: 'password',
}

const defaultTokenKeyField = {
  autogeneratePattern: '[a-zA-Z0-9]{50}',
  help: '',
  hidden: true,
  id: 'text2504183744',
  max: 60,
  min: 30,
  name: 'tokenKey',
  pattern: '',
  presentable: false,
  primaryKey: false,
  required: true,
  system: true,
  type: 'text',
}

const defaultEmailField = {
  exceptDomains: [],
  help: '',
  hidden: false,
  id: 'email3885137012',
  name: 'email',
  onlyDomains: [],
  presentable: false,
  required: true,
  system: true,
  type: 'email',
}

const defaultEmailVisibilityField = {
  help: '',
  hidden: false,
  id: 'bool1547992806',
  name: 'emailVisibility',
  presentable: false,
  required: false,
  system: true,
  type: 'bool',
}

const defaultVerifiedField = {
  help: '',
  hidden: false,
  id: 'bool256245529',
  name: 'verified',
  presentable: false,
  required: false,
  system: true,
  type: 'bool',
}

function createdField() {
  return {
    hidden: false,
    id: '',
    name: 'created',
    onCreate: true,
    onUpdate: false,
    presentable: false,
    system: false,
    type: 'autodate',
  }
}

function updatedField() {
  return {
    hidden: false,
    id: '',
    name: 'updated',
    onCreate: true,
    onUpdate: true,
    presentable: false,
    system: false,
    type: 'autodate',
  }
}

const FALLBACK_SCAFFOLDS = {
  base: {
    createRule: null,
    deleteRule: null,
    fields: [defaultTextIdField],
    id: '',
    indexes: [],
    listRule: null,
    name: '',
    system: false,
    type: 'base',
    updateRule: null,
    viewRule: null,
  },
  auth: {
    createRule: null,
    deleteRule: null,
    fields: [
      defaultTextIdField,
      defaultPasswordField,
      defaultTokenKeyField,
      defaultEmailField,
      defaultEmailVisibilityField,
      defaultVerifiedField,
    ],
    id: '',
    indexes: [
      'CREATE UNIQUE INDEX `idx_tokenKey_nbi3y5v74c` ON `` (`tokenKey`)',
      "CREATE UNIQUE INDEX `idx_email_nbi3y5v74c` ON `` (`email`) WHERE `email` != ''",
    ],
    listRule: null,
    name: '',
    system: false,
    type: 'auth',
    updateRule: null,
    viewRule: null,
    ...defaultAuthOptions(),
  },
  view: {
    createRule: null,
    deleteRule: null,
    fields: [],
    id: '',
    indexes: [],
    listRule: null,
    name: '',
    system: false,
    type: 'view',
    updateRule: null,
    viewRule: null,
    viewQuery: '',
  },
}

function refreshScaffoldIndexNames(indexes) {
  if (!Array.isArray(indexes) || !indexes.length) return indexes || []
  const suffix = randomChars(10)
  return indexes.map((sql) => {
    const parsed = parseIndex(sql)
    if (!parsed || !parsed.columns.length) return sql
    const columnPart = parsed.columns
      .map((column) => column.name)
      .join('_')
      .replace(/[^\w]/g, '_')
    parsed.indexName = `idx_${columnPart}_${suffix}`
    return buildIndex(parsed) || sql
  })
}

export function getScaffold(type, scaffolds) {
  const source = scaffolds?.[type] || FALLBACK_SCAFFOLDS[type] || FALLBACK_SCAFFOLDS.base
  const clone = deepClone(source)
  if (type === 'auth') {
    // The server scaffolds include random unique index names; regenerate them each
    // time a draft is created so that multiple new auth collections don't collide.
    clone.indexes = refreshScaffoldIndexNames(clone.indexes)
  }
  return clone
}

export function getNewCollectionDraft(type = 'base', scaffolds = {}) {
  const scaffold = getScaffold(type, scaffolds)
  scaffold.id = ''
  scaffold.name = ''
  scaffold.system = false
  scaffold.created = ''
  scaffold.updated = ''
  scaffold.fields = Array.isArray(scaffold.fields) ? scaffold.fields : []
  scaffold.indexes = Array.isArray(scaffold.indexes) ? scaffold.indexes : []
  if (type === 'view') {
    scaffold.fields = []
    scaffold.indexes = []
    scaffold.viewQuery = scaffold.viewQuery || ''
    scaffold.createRule = null
    scaffold.updateRule = null
    scaffold.deleteRule = null
  } else {
    const hasCreated = scaffold.fields.some((f) => f.name === 'created')
    const hasUpdated = scaffold.fields.some((f) => f.name === 'updated')
    if (!hasCreated) scaffold.fields.push(createdField())
    if (!hasUpdated) scaffold.fields.push(updatedField())
  }
  return attachUiKeys(scaffold)
}

export function attachUiKeys(collection, oldFields = []) {
  const next = deepClone(collection)
  if (!Array.isArray(next.fields)) next.fields = []
  const oldById = new Map()
  const oldByName = new Map()
  ;(oldFields || []).forEach((field) => {
    if (field?.id) oldById.set(field.id, field.__key)
    if (field?.name) oldByName.set(field.name, field.__key)
  })
  const used = new Set()
  next.fields = next.fields.map((field) => {
    let key = field.__key
    if (!key && field.id && oldById.has(field.id) && !used.has(oldById.get(field.id))) {
      key = oldById.get(field.id)
    }
    if (!key && field.name && oldByName.has(field.name) && !used.has(oldByName.get(field.name))) {
      key = oldByName.get(field.name)
    }
    if (!key || used.has(key)) key = nextUiKey()
    used.add(key)
    return { ...field, __key: key }
  })
  return next
}

export function prepareCollectionForUi(collection, oldFields = []) {
  const draft = attachUiKeys(collection, oldFields)
  if (!Array.isArray(draft.indexes)) draft.indexes = []
  return draft
}

export function switchCollectionType(current, target, scaffolds) {
  const scaffold = getScaffold(target, scaffolds)
  const next = { ...scaffold, name: current.name || '', type: target }
  const ruleKeys = ['listRule', 'viewRule', 'createRule', 'updateRule', 'deleteRule']
  ruleKeys.forEach((key) => {
    if (Object.prototype.hasOwnProperty.call(current, key)) next[key] = current[key]
  })
  if (target === 'view') {
    next.listRule = current.listRule ?? null
    next.viewRule = current.viewRule ?? null
    next.createRule = null
    next.updateRule = null
    next.deleteRule = null
    next.fields = []
    next.indexes = []
    next.viewQuery = current.viewQuery || ''
    return attachUiKeys(next, current.fields)
  }

  const scaffoldFields = Array.isArray(scaffold.fields) ? scaffold.fields : []
  const merged = scaffoldFields.map((field) => ({ ...field }))
  const candidates = (current.fields || []).filter((field) => field && !field['@ToDelete'])
  for (const field of candidates) {
    if (field.system) continue
    if (merged.some((item) => item.name === field.name)) continue
    merged.push({ ...field })
  }
  if (!merged.some((field) => field.name === 'created')) merged.push(createdField())
  if (!merged.some((field) => field.name === 'updated')) merged.push(updatedField())
  next.fields = merged

  const fieldNames = new Set(merged.map((field) => field.name))
  const resultIndexes = []
  const seenNames = new Set()
  const addIndex = (sql) => {
    const parsed = parseIndex(sql)
    if (!parsed) return
    if (current.name) parsed.tableName = current.name
    const names = parsed.columns.map((column) => column.name)
    if (!names.every((name) => fieldNames.has(name))) return
    const lowered = parsed.indexName.toLowerCase()
    if (seenNames.has(lowered)) return
    seenNames.add(lowered)
    resultIndexes.push(buildIndex(parsed) || sql)
  }
  ;(scaffold.indexes || []).forEach(addIndex)
  ;(current.indexes || []).forEach(addIndex)
  next.indexes = resultIndexes
  return attachUiKeys(next, current.fields)
}

const FIELD_DEFAULTS = {
  text: {
    min: 0,
    max: 0,
    pattern: '',
    autogeneratePattern: '',
    primaryKey: false,
  },
  editor: { maxSize: 0, convertURLs: false },
  number: { min: null, max: null, onlyInt: false },
  bool: {},
  email: { exceptDomains: [], onlyDomains: [] },
  url: { exceptDomains: [], onlyDomains: [] },
  date: { min: '', max: '' },
  autodate: { onCreate: true, onUpdate: false },
  file: { maxSelect: 1, maxSize: 0, mimeTypes: [], thumbs: [], protected: false },
  relation: { collectionId: '', cascadeDelete: false, minSelect: 0, maxSelect: 1 },
  select: { values: [], maxSelect: 1 },
  json: { maxSize: 0 },
  geoPoint: {},
  password: { min: 0, max: 0, cost: 0, pattern: '' },
}

export function createFieldDraft(type, fields) {
  const name = uniqueFieldName(type, fields)
  const base = {
    id: '',
    name,
    type,
    system: false,
    hidden: false,
    presentable: false,
  }
  if (type !== 'autodate') {
    base.required = false
    base.help = ''
  }
  const field = { ...base, ...deepClone(FIELD_DEFAULTS[type] || {}) }
  return { ...field, __key: nextUiKey() }
}

export function duplicateFieldDraft(field, fields) {
  const copy = deepClone(field)
  stripInternalKeys(copy)
  copy.id = ''
  copy.system = false
  if (Object.prototype.hasOwnProperty.call(copy, 'primaryKey')) copy.primaryKey = false
  delete copy['@toDelete']
  const baseName = `${copy.name || field.type}_copy`
  copy.name = uniqueName(baseName, (fields || []).map((f) => f?.name))
  return { ...copy, __key: nextUiKey() }
}

function isPlainObject(value) {
  return !!value && typeof value === 'object' && !Array.isArray(value)
}

export function stripInternalKeys(value) {
  if (Array.isArray(value)) return value.map(stripInternalKeys)
  if (!isPlainObject(value)) return value
  const out = {}
  for (const [key, val] of Object.entries(value)) {
    if (key.startsWith('__') || key === '@toDelete') continue
    out[key] = stripInternalKeys(val)
  }
  return out
}

export function serializeCollection(collection) {
  const clone = deepClone(collection)
  clone.fields = (clone.fields || []).filter((field) => !field?.['@toDelete'])
  if (!Array.isArray(clone.indexes)) clone.indexes = []
  return stripInternalKeys(clone)
}

export function serializeForSave(collection, { isNew = false } = {}) {
  const payload = serializeCollection(collection)
  if (isNew && !payload.id) delete payload.id
  return payload
}

export function collectionsEqual(a, b) {
  return JSON.stringify(serializeCollection(a)) === JSON.stringify(serializeCollection(b))
}

export function remapFieldErrors(errorData, mapping) {
  if (!errorData || !errorData.fields || !mapping) return errorData
  if (typeof errorData.fields !== 'object') return errorData
  const fields = {}
  for (const [key, value] of Object.entries(errorData.fields)) {
    if (/^\d+$/.test(key)) {
      const sourceIndex = Number(key)
      const targetIndex = mapping[sourceIndex]
      if (targetIndex != null) fields[String(targetIndex)] = value
    } else {
      fields[key] = value
    }
  }
  return { ...errorData, fields }
}

export function buildFieldIndexMapping(draft) {
  const mapping = []
  ;(draft.fields || []).forEach((field, index) => {
    if (!field?.['@toDelete']) mapping.push(index)
  })
  return mapping
}

// ---- Index SQL parse/build ----

function unquoteIdentifier(value) {
  let text = String(value ?? '').trim()
  text = text.replace(/^[`"']|[`"']$/g, '')
  if (text.startsWith('[') && text.endsWith(']')) text = text.slice(1, -1)
  return text.trim()
}

function splitColumns(raw) {
  const chunks = []
  let current = ''
  let depth = 0
  let quote = null
  for (let i = 0; i < raw.length; i += 1) {
    const ch = raw[i]
    if (quote) {
      current += ch
      if (ch === quote) quote = null
      continue
    }
    if (ch === '`' || ch === '"' || ch === "'") {
      quote = ch
      current += ch
      continue
    }
    if (ch === '(') depth += 1
    if (ch === ')') depth = Math.max(0, depth - 1)
    if (ch === ',' && depth === 0) {
      chunks.push(current)
      current = ''
      continue
    }
    current += ch
  }
  if (current.trim()) chunks.push(current)
  return chunks
}

export function parseIndex(sql) {
  if (!sql || typeof sql !== 'string') return null
  const match = sql.match(
    /^\s*create\s+(unique\s+)?\s*index\s*(if\s+not\s+exists\s+)?(\S*)\s+on\s+(\S*)\s*\(([\s\S]*?)\)(?:\s+where\s+([\s\S]*?))?\s*$/i,
  )
  if (!match) return null
  const [, unique, ifNotExists, rawName, rawTable, rawColumns, where] = match
  const columns = []
  for (const chunk of splitColumns(rawColumns)) {
    const parsed = chunk.match(
      /^\s*([\s\S]+?)(?:\s+collate\s+([\w]+))?(?:\s+(asc|desc))?\s*$/i,
    )
    if (!parsed) return null
    const name = unquoteIdentifier(parsed[1])
    if (!name) return null
    columns.push({
      name,
      collate: parsed[2] || '',
      sort: parsed[3] ? parsed[3].toUpperCase() : '',
    })
  }
  if (!columns.length) return null
  return {
    unique: !!unique,
    ifNotExists: !!ifNotExists,
    indexName: unquoteIdentifier(rawName),
    tableName: unquoteIdentifier(rawTable),
    columns,
    where: where ? where.trim() : '',
  }
}

export function buildIndex(parsed) {
  if (!parsed || !Array.isArray(parsed.columns) || !parsed.columns.length) return ''
  const columnsSql = parsed.columns.map((column) => {
    const name = String(column.name || '').trim()
    const expr = /[()\s]/.test(name) ? name : `\`${name}\``
    let out = expr
    if (column.collate) out += ` COLLATE ${column.collate}`
    if (column.sort) out += ` ${String(column.sort).toUpperCase()}`
    return out
  })
  const joined = columnsSql.length > 1 ? `\n  ${columnsSql.join(',\n  ')}\n` : columnsSql.join(', ')
  let sql = `CREATE ${parsed.unique ? 'UNIQUE ' : ''}INDEX ${
    parsed.ifNotExists ? 'IF NOT EXISTS ' : ''
  }\`${parsed.indexName || ''}\` ON \`${parsed.tableName || ''}\` (${joined})`
  if (parsed.where && parsed.where.trim()) sql += ` WHERE ${parsed.where.trim()}`
  return sql
}

export function indexColumnNames(sql) {
  const parsed = parseIndex(sql)
  if (!parsed) return []
  return parsed.columns.map((column) => column.name)
}

export function replaceIndexColumn(sql, oldName, newName, fallbackTableName = '') {
  const parsed = parseIndex(sql)
  if (!parsed) return sql
  let changed = false
  const columns = parsed.columns.map((column) => {
    if (column.name === oldName) {
      changed = true
      return { ...column, name: newName }
    }
    return column
  })
  if (!changed) return sql
  parsed.columns = columns
  if (!parsed.tableName && fallbackTableName) parsed.tableName = fallbackTableName
  return buildIndex(parsed) || sql
}

function indexNameFromSql(sql) {
  const parsed = parseIndex(sql)
  return parsed?.indexName || ''
}

export function generateIndexName(collectionName, columns, existingIndexes) {
  const cleanCollection = slugifyName(collectionName || 'collection') || 'collection'
  const columnPart = (columns || [])
    .map((name) => slugifyName(name).replace(/_+/g, '_'))
    .filter(Boolean)
    .join('_')
  const base = `idx_${columnPart || 'index'}_${cleanCollection}`.slice(0, 55)
  const taken = new Set(
    (existingIndexes || []).map((sql) => indexNameFromSql(sql).toLowerCase()).filter(Boolean),
  )
  let candidate = base
  let counter = 2
  while (taken.has(candidate.toLowerCase())) {
    candidate = `${base}_${counter}`
    counter += 1
  }
  return candidate
}

export function rewriteIndexForDuplicate(sql, newTableName, takenNames) {
  const parsed = parseIndex(sql)
  if (!parsed) return sql
  parsed.tableName = newTableName
  const base = parsed.indexName || `idx_${newTableName}`
  let candidate = `${base}_${randomChars(3)}`
  let guard = 0
  while (takenNames.has(candidate.toLowerCase()) && guard < 20) {
    candidate = `${base}_${randomChars(3)}`
    guard += 1
  }
  takenNames.add(candidate.toLowerCase())
  parsed.indexName = candidate
  return buildIndex(parsed) || sql
}

export function collectAllIndexNames(collections) {
  const names = new Set()
  for (const collection of collections || []) {
    for (const sql of collection?.indexes || []) {
      const name = indexNameFromSql(sql)
      if (name) names.add(name.toLowerCase())
    }
  }
  return names
}

export function duplicateCollectionModel(source, collections = []) {
  const clone = serializeCollection(source)
  const existingNames = (collections || []).map((c) => c?.name).filter(Boolean)
  let baseName = `${clone.name || 'collection'}_duplicate`
  let name = baseName
  let counter = 2
  const lowered = new Set(existingNames.map((n) => String(n).toLowerCase()))
  while (lowered.has(name.toLowerCase())) {
    name = `${baseName}_${counter}`
    counter += 1
  }
  clone.id = ''
  clone.system = false
  clone.name = name
  clone.created = ''
  clone.updated = ''
  clone.fields = (clone.fields || [])
    .filter((field) => !field?.['@toDelete'])
    .map((field) => ({ ...field, id: '' }))
  if (clone.type === 'view') {
    clone.indexes = []
  } else {
    const takenIndexNames = collectAllIndexNames(collections)
    clone.indexes = (clone.indexes || []).map((sql) =>
      rewriteIndexForDuplicate(sql, name, takenIndexNames),
    )
  }
  return prepareCollectionForUi(clone)
}
