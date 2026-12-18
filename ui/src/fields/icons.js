export const fieldIcons = {
  text: 'bi-textarea-t',
  editor: 'bi-pencil-square',
  number: 'bi-hash',
  bool: 'bi-toggle-on',
  email: 'bi-envelope',
  url: 'bi-link-45deg',
  date: 'bi-calendar-event',
  autodate: 'bi-calendar-check',
  select: 'bi-list-ul',
  json: 'bi-braces',
  file: 'bi-images',
  relation: 'bi-diagram-3',
  password: 'bi-key',
  geoPoint: 'bi-geo-alt',
}

export const fieldLabels = {
  text: 'Plain text',
  editor: 'Rich editor',
  number: 'Number',
  bool: 'Bool',
  email: 'Email',
  url: 'URL',
  date: 'Datetime',
  autodate: 'Autodate',
  select: 'Select',
  json: 'JSON',
  file: 'File',
  relation: 'Relation',
  password: 'Password',
  geoPoint: 'Geo Point',
}

export function getFieldIcon(type) {
  return fieldIcons[type] || 'bi-input-cursor-text'
}

export function getFieldLabel(type) {
  return fieldLabels[type] || String(type || 'Field')
}
