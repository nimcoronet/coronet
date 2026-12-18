const TYPE_ORDER = { auth: 0, base: 1, view: 2 }

export function sortCollectionsForExport(list) {
  return [...(list || [])].sort((a, b) => {
    const typeDiff = (TYPE_ORDER[a?.type] ?? 9) - (TYPE_ORDER[b?.type] ?? 9)
    if (typeDiff !== 0) return typeDiff
    const aSystem = a?.system ? 1 : 0
    const bSystem = b?.system ? 1 : 0
    if (aSystem !== bSystem) return aSystem - bSystem
    return String(a?.name || '').localeCompare(String(b?.name || ''))
  })
}

export function stripCollection(collection) {
  const copy = JSON.parse(JSON.stringify(collection || {}))
  delete copy.created
  delete copy.updated
  if (copy.oauth2 && typeof copy.oauth2 === 'object') {
    delete copy.oauth2.providers
  }
  return copy
}

export function deepEqual(a, b) {
  if (a === b) return true
  if (a == null || b == null) return a === b
  if (Array.isArray(a) || Array.isArray(b)) {
    if (!Array.isArray(a) || !Array.isArray(b) || a.length !== b.length) return false
    return a.every((item, index) => deepEqual(item, b[index]))
  }
  if (typeof a === 'object' && typeof b === 'object') {
    const keysA = Object.keys(a).filter((key) => a[key] !== undefined)
    const keysB = Object.keys(b).filter((key) => b[key] !== undefined)
    if (keysA.length !== keysB.length) return false
    return keysA.every((key) => Object.prototype.hasOwnProperty.call(b, key) && deepEqual(a[key], b[key]))
  }
  return false
}

export function parseImportedCollections(text) {
  const value = String(text ?? '')
  if (!value.trim()) return { collections: [], error: '' }
  let data
  try {
    data = JSON.parse(value)
  } catch {
    return { collections: [], error: 'Invalid collections configuration.' }
  }
  if (!Array.isArray(data)) {
    return { collections: [], error: 'Invalid collections configuration.' }
  }

  const seenCollections = new Set()
  const collections = []
  for (const raw of data) {
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
      return { collections: [], error: 'Invalid collections configuration.' }
    }
    const collection = stripCollection(raw)
    if (collection.id != null) {
      if (seenCollections.has(collection.id)) continue
      seenCollections.add(collection.id)
    }
    if (Array.isArray(collection.fields)) {
      const seenFields = new Set()
      collection.fields = collection.fields.filter((field) => {
        if (!field || typeof field !== 'object') return false
        if (field.id != null) {
          if (seenFields.has(field.id)) return false
          seenFields.add(field.id)
        }
        return true
      })
    }
    collections.push(collection)
  }
  return { collections, error: '' }
}

export function isValidCollectionsList(collections) {
  return (
    Array.isArray(collections) &&
    collections.length > 0 &&
    collections.every(
      (collection) =>
        collection &&
        typeof collection === 'object' &&
        typeof collection.id === 'string' &&
        collection.id.trim() !== '' &&
        typeof collection.name === 'string' &&
        collection.name.trim() !== '',
    )
  )
}

export function computeCollectionsDiff(oldCollections, newCollections, deleteMissing) {
  const oldById = new Map()
  for (const collection of oldCollections || []) {
    if (collection?.id != null) oldById.set(collection.id, collection)
  }
  const newById = new Map()
  for (const collection of newCollections || []) {
    if (collection?.id != null) newById.set(collection.id, collection)
  }

  const added = []
  const changed = []
  const deleted = []
  const pairs = []

  for (const oldCollection of oldCollections || []) {
    const newCollection = newById.get(oldCollection.id)
    if (!newCollection) {
      if (deleteMissing) {
        deleted.push(oldCollection)
        pairs.push({ type: 'deleted', old: oldCollection })
      }
    } else if (!deepEqual(oldCollection, newCollection)) {
      changed.push({ old: oldCollection, new: newCollection })
      pairs.push({ type: 'changed', old: oldCollection, new: newCollection })
    }
  }

  for (const newCollection of newCollections || []) {
    if (!oldById.has(newCollection.id)) {
      added.push(newCollection)
      pairs.push({ type: 'added', new: newCollection })
    }
  }

  return {
    added,
    changed,
    deleted,
    pairs,
    hasChanges: added.length > 0 || changed.length > 0 || deleted.length > 0,
  }
}

export function getDeletedItems(oldCollections, newCollections, deleteMissing) {
  if (!deleteMissing) return []
  const newById = new Map()
  for (const collection of newCollections || []) {
    if (collection?.id != null) newById.set(collection.id, collection)
  }
  const items = []
  for (const oldCollection of oldCollections || []) {
    const newCollection = newById.get(oldCollection?.id)
    if (!newCollection) {
      items.push(`${oldCollection.name}.*`)
      continue
    }
    const newFieldIds = new Set((newCollection.fields || []).map((field) => field?.id))
    for (const field of oldCollection.fields || []) {
      if (!newFieldIds.has(field?.id)) {
        items.push(`${oldCollection.name}.${field?.name} (${field?.id})`)
      }
    }
  }
  return items
}

export function hasIdReplacements(newCollections, oldCollections) {
  const oldByName = new Map()
  for (const collection of oldCollections || []) {
    if (collection?.name) oldByName.set(collection.name, collection)
  }
  for (const newCollection of newCollections || []) {
    const oldCollection = oldByName.get(newCollection?.name)
    if (!oldCollection) continue
    if (
      newCollection?.id &&
      oldCollection.id &&
      newCollection.id !== oldCollection.id
    ) {
      return true
    }
    const oldFieldsByName = new Map()
    for (const field of oldCollection.fields || []) {
      if (field?.name) oldFieldsByName.set(field.name, field)
    }
    for (const field of newCollection.fields || []) {
      const oldField = oldFieldsByName.get(field?.name)
      if (oldField?.id && field?.id && oldField.id !== field.id) return true
    }
  }
  return false
}

export function replaceImportedIds(newCollections, oldCollections) {
  const oldByName = new Map()
  for (const collection of oldCollections || []) {
    if (collection?.name) oldByName.set(collection.name, collection)
  }
  const collectionIdMap = new Map()
  const fieldIdMap = new Map()

  for (const newCollection of newCollections || []) {
    const oldCollection = oldByName.get(newCollection?.name)
    if (!oldCollection) continue
    if (newCollection.id && oldCollection.id && newCollection.id !== oldCollection.id) {
      collectionIdMap.set(newCollection.id, oldCollection.id)
    }
    const oldFieldsByName = new Map()
    for (const field of oldCollection.fields || []) {
      if (field?.name) oldFieldsByName.set(field.name, field)
    }
    for (const field of newCollection.fields || []) {
      const oldField = oldFieldsByName.get(field?.name)
      if (oldField?.id && field?.id && oldField.id !== field.id) {
        fieldIdMap.set(field.id, oldField.id)
      }
    }
  }

  if (!collectionIdMap.size && !fieldIdMap.size) {
    return { collections: newCollections, changed: false }
  }

  const clone = JSON.parse(JSON.stringify(newCollections || []))
  const replacements = [...collectionIdMap.entries(), ...fieldIdMap.entries()].sort(
    (a, b) => b[0].length - a[0].length,
  )
  const replaceInString = (input) => {
    let output = String(input)
    for (const [from, to] of replacements) {
      if (from && output.includes(from)) output = output.split(from).join(to)
    }
    return output
  }

  for (const collection of clone) {
    if (collectionIdMap.has(collection.id)) {
      collection.id = collectionIdMap.get(collection.id)
    }
    for (const field of collection.fields || []) {
      if (fieldIdMap.has(field.id)) field.id = fieldIdMap.get(field.id)
      if (field.collectionId && collectionIdMap.has(field.collectionId)) {
        field.collectionId = collectionIdMap.get(field.collectionId)
      }
    }
    if (Array.isArray(collection.indexes)) {
      collection.indexes = collection.indexes.map((index) => replaceInString(index))
    }
  }

  return { collections: clone, changed: true }
}
