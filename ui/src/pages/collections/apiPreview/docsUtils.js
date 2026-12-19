import { pb } from '../../../pb.js'

export const DOC_LINKS = {
  jsSdk: 'https://ganigeorgiev.com/pocketbase/js-sdk',
  dartSdk: 'https://ganigeorgiev.com/pocketbase/dart-sdk',
  fileUpload: 'https://pocketbase.io/docs/files-handling',
  fields: 'https://pocketbase.io/docs/collections/#fields',
  realtime: 'https://pocketbase.io/docs/api-realtime/',
  oauth2: 'https://pocketbase.io/docs/authentication#authenticate-with-oauth2',
}

export function dedent(value) {
  const text = String(value ?? '')
    .replace(/^\n+/, '')
    .replace(/\s+$/, '')
  const lines = text.split('\n')
  const indents = lines
    .filter((line) => line.trim())
    .map((line) => line.match(/^[ \t]*/)[0].length)
  const min = indents.length ? Math.min(...indents) : 0
  return lines.map((line) => line.slice(min)).join('\n')
}

export function getApiExampleURL() {
  let url
  const base = pb.baseURL || '../'
  if (base.startsWith('http://') || base.startsWith('https://')) {
    url = base
  } else {
    url = window.location.href
    const start = url.indexOf('/_/')
    if (start >= 0) {
      url = url.substring(0, start)
    } else {
      url = window.location.origin
    }
  }
  return url.replace('//localhost', '//127.0.0.1')
}

export function randomString(
  length,
  alphabet = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789',
) {
  let result = ''
  for (let i = 0; i < length; i++) {
    result += alphabet[Math.floor(Math.random() * alphabet.length)]
  }
  return result
}

export function sentenize(value, stopCheck = true) {
  if (typeof value !== 'string') return ''
  let text = value.trim().split('_').join(' ')
  if (text === '') return text
  text = text[0].toUpperCase() + text.substring(1)
  if (stopCheck) {
    const lastChar = text[text.length - 1]
    if (lastChar !== '.' && lastChar !== '?' && lastChar !== '!') text += '.'
  }
  return text
}

export function dummyData(field, forSubmit = false) {
  const f = field || {}
  switch (f.type) {
    case 'text':
      return f.primaryKey ? randomString(15) : 'example text'
    case 'editor':
      return 'Lorem ipsum dolor sit amet...'
    case 'number':
      return 123.456
    case 'bool':
      return Math.floor(Math.random() * 2) === 0
    case 'email':
      return `test_${randomString(3, '123567890')}@example.com`
    case 'url':
      return 'https://example.com'
    case 'date':
      return new Date().toISOString().replaceAll('T', ' ')
    case 'autodate':
      return forSubmit ? undefined : new Date().toISOString().replaceAll('T', ' ')
    case 'file': {
      if (forSubmit) {
        if ((f.maxSelect || 0) > 1) {
          return [`[[new File([...], 'test1.txt')]]`, `[[new File([...], 'test2.txt')]]`]
        }
        return `[[new File([...], 'test1.txt')]]`
      }
      if ((f.maxSelect || 0) > 1) {
        return [`test1_${randomString(10)}.txt`, `test2_${randomString(10)}.txt`]
      }
      return `test_${randomString(10)}.txt`
    }
    case 'relation':
      return (f.maxSelect || 0) > 1 ? ['RECORD_ID1', 'RECORD_ID2'] : 'RECORD_ID'
    case 'select':
      if ((f.maxSelect || 0) > 1) return (f.values || []).slice(0, 2)
      return (f.values || [])[0] || ''
    case 'json':
      return { example: 123 }
    case 'geoPoint':
      return { lon: 0, lat: 0 }
    default:
      return '[[DATA]]'
  }
}

export function getDummyFieldsData(collection, forSubmit = false) {
  const fields = collection?.fields || []
  const result = {}
  for (const field of fields) {
    if (!field || field.hidden || !field.name) continue
    const value = dummyData(field, forSubmit)
    if (value !== undefined) result[field.name] = value
  }
  return result
}

export function getDummyRecord(collection) {
  return {
    collectionId: collection?.id || '',
    collectionName: collection?.name || '',
    ...getDummyFieldsData(collection),
  }
}

export function fullDummyPayload(collection, forUpdate = false) {
  const payload = { ...getDummyFieldsData(collection, true) }
  delete payload.id
  if (collection?.type === 'auth') {
    if (forUpdate) {
      payload.oldPassword = '987654321'
      delete payload.email
    }
    payload.password = '123456789'
    payload.passwordConfirm = '123456789'
    delete payload.verified
  }
  return payload
}

export function primitivesDummyPayload(collection, forUpdate = false) {
  const payload = fullDummyPayload(collection, forUpdate)
  for (const prop of Object.keys(payload)) {
    const value = payload[prop]
    const type = typeof value
    if (
      (typeof value === 'string' && value.startsWith('[[')) ||
      (!['number', 'string', 'boolean'].includes(type) && !Array.isArray(value))
    ) {
      delete payload[prop]
    }
  }
  return payload
}

export function replaceDummyPayloadPlaceholder(payloadStr) {
  return String(payloadStr).replaceAll('"[[', '').replaceAll(']]"', '')
}

export function errorJson(status, message, data = {}) {
  return JSON.stringify({ status, message, data }, null, 2)
}

export function fieldDocType(field) {
  if (!field) return 'Mixed'
  if (field.type === 'file') return 'File'
  const value = dummyData(field, true)
  const type = typeof value
  if (type === 'string') return 'String'
  if (type === 'number') return 'Number'
  if (type === 'boolean') return 'Boolean'
  if (Array.isArray(value)) return 'Array'
  if (value && type === 'object') return 'Object'
  return 'Mixed'
}
