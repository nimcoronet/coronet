import TextInput, { TextCell } from './TextInput.jsx'
import NumberInput, { NumberCell } from './NumberInput.jsx'
import BoolInput, { BoolCell } from './BoolInput.jsx'
import EmailInput, { EmailCell } from './EmailInput.jsx'
import UrlInput, { UrlCell } from './UrlInput.jsx'
import EditorInput, { EditorCell } from './EditorInput.jsx'
import DateInput, { DateCell } from './DateInput.jsx'
import AutodateInput, { AutodateCell } from './AutodateInput.jsx'
import SelectInput, { SelectCell } from './SelectInput.jsx'
import JsonInput, { JsonCell } from './JsonInput.jsx'
import FileInput, { FileCell } from './FileInput.jsx'
import RelationInput, { RelationCell } from './RelationInput.jsx'
import PasswordInput, { PasswordCell } from './PasswordInput.jsx'
import GeoPointInput, { GeoPointCell } from './GeoPointInput.jsx'
import { getFieldIcon, getFieldLabel } from './icons.js'

const registry = {
  text: { Input: TextInput, Cell: TextCell, icon: getFieldIcon('text') },
  number: { Input: NumberInput, Cell: NumberCell, icon: getFieldIcon('number') },
  bool: { Input: BoolInput, Cell: BoolCell, icon: getFieldIcon('bool') },
  email: { Input: EmailInput, Cell: EmailCell, icon: getFieldIcon('email') },
  url: { Input: UrlInput, Cell: UrlCell, icon: getFieldIcon('url') },
  editor: { Input: EditorInput, Cell: EditorCell, icon: getFieldIcon('editor') },
  date: { Input: DateInput, Cell: DateCell, icon: getFieldIcon('date') },
  autodate: { Input: AutodateInput, Cell: AutodateCell, icon: getFieldIcon('autodate') },
  select: { Input: SelectInput, Cell: SelectCell, icon: getFieldIcon('select') },
  json: { Input: JsonInput, Cell: JsonCell, icon: getFieldIcon('json') },
  file: { Input: FileInput, Cell: FileCell, icon: getFieldIcon('file') },
  relation: { Input: RelationInput, Cell: RelationCell, icon: getFieldIcon('relation') },
  password: { Input: PasswordInput, Cell: PasswordCell, icon: getFieldIcon('password') },
  geoPoint: { Input: GeoPointInput, Cell: GeoPointCell, icon: getFieldIcon('geoPoint') },
}

export const fallbackField = {
  Input: TextInput,
  Cell: TextCell,
  icon: getFieldIcon('text'),
}

export function getFieldType(type) {
  return registry[type] || fallbackField
}

export function getFieldInput(type) {
  return getFieldType(type).Input
}

export function getFieldCell(type) {
  return getFieldType(type).Cell
}

export { getFieldIcon, getFieldLabel }
export default registry
