import TextOptions from './TextOptions.jsx'
import EditorOptions from './EditorOptions.jsx'
import NumberOptions from './NumberOptions.jsx'
import BoolOptions from './BoolOptions.jsx'
import EmailOptions from './EmailOptions.jsx'
import UrlOptions from './UrlOptions.jsx'
import DateOptions from './DateOptions.jsx'
import AutodateOptions from './AutodateOptions.jsx'
import FileOptions from './FileOptions.jsx'
import RelationOptions from './RelationOptions.jsx'
import SelectOptions from './SelectOptions.jsx'
import JsonOptions from './JsonOptions.jsx'
import GeoPointOptions from './GeoPointOptions.jsx'
import PasswordOptions from './PasswordOptions.jsx'

export const FIELD_TYPES = [
  { type: 'text', label: 'Plain text', icon: 'bi-type', options: TextOptions },
  { type: 'editor', label: 'Rich editor', icon: 'bi-pencil-square', options: EditorOptions },
  { type: 'number', label: 'Number', icon: 'bi-hash', options: NumberOptions },
  { type: 'bool', label: 'Bool', icon: 'bi-toggle-on', options: BoolOptions },
  { type: 'email', label: 'Email', icon: 'bi-envelope', options: EmailOptions },
  { type: 'url', label: 'URL', icon: 'bi-link-45deg', options: UrlOptions },
  { type: 'date', label: 'Datetime', icon: 'bi-calendar-event', options: DateOptions },
  { type: 'autodate', label: 'Autodate', icon: 'bi-calendar-check', options: AutodateOptions },
  { type: 'file', label: 'File', icon: 'bi-image', options: FileOptions },
  { type: 'relation', label: 'Relation', icon: 'bi-diagram-3', options: RelationOptions },
  { type: 'select', label: 'Select', icon: 'bi-list-check', options: SelectOptions },
  { type: 'json', label: 'JSON', icon: 'bi-braces', options: JsonOptions },
  { type: 'geoPoint', label: 'Geo point', icon: 'bi-geo-alt', options: GeoPointOptions },
  { type: 'password', label: 'Password', icon: 'bi-lock', options: PasswordOptions },
]

export const fieldOptions = Object.fromEntries(
  FIELD_TYPES.map((item) => [item.type, item.options]),
)

export const fieldTypeMeta = Object.fromEntries(
  FIELD_TYPES.map((item) => [
    item.type,
    { type: item.type, label: item.label, icon: item.icon },
  ]),
)

export function getFieldOptions(type) {
  return fieldOptions[type] || null
}

export default fieldOptions
