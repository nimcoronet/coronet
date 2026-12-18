import Dropdown from '../../components/Dropdown.jsx'
import Field from '../../components/Field.jsx'
import TagsInput from '../../components/TagsInput.jsx'
import Toggle from '../../components/Toggle.jsx'

export const MIME_PRESETS = {
  Images: ['image/jpeg', 'image/png', 'image/svg+xml', 'image/gif', 'image/webp'],
  Documents: [
    'application/pdf',
    'application/msword',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'application/vnd.ms-excel',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  ],
  Videos: ['video/mp4', 'video/mpeg', 'video/x-msvideo', 'video/quicktime', 'video/3gpp'],
  Archives: [
    'application/zip',
    'application/x-7z-compressed',
    'application/x-rar-compressed',
    'application/x-tar',
  ],
}

function toInt(value) {
  const parsed = Number.parseInt(value, 10)
  return Number.isFinite(parsed) && parsed > 0 ? parsed : 0
}

export default function FileOptions({ field, fieldIndex, errors, onChange, disabled = false }) {
  const name = (prop) => `fields.${fieldIndex}.${prop}`
  const maxSelect = field.maxSelect ?? 1
  const multiple = maxSelect > 1
  const mimeTypes = Array.isArray(field.mimeTypes) ? field.mimeTypes : []
  const thumbs = Array.isArray(field.thumbs) ? field.thumbs : []

  const handleMode = (mode) => {
    if (mode === 'single') {
      onChange({ maxSelect: 1 })
    } else {
      onChange({ maxSelect: maxSelect > 1 ? maxSelect : 10 })
    }
  }

  const addPreset = (key) => {
    const preset = MIME_PRESETS[key] || []
    const next = [...mimeTypes]
    for (const item of preset) {
      if (!next.includes(item)) next.push(item)
    }
    onChange({ mimeTypes: next })
  }

  const presetItems = Object.keys(MIME_PRESETS).map((key) => ({
    key,
    label: key,
    icon: 'bi-plus-lg',
    onClick: () => addPreset(key),
  }))

  return (
    <>
      <div className="row g-3 mb-3">
        <div className="col-sm-6">
          <label className="form-label mb-1" htmlFor={`fields_${fieldIndex}_file_mode`}>
            Selection
          </label>
          <select
            id={`fields_${fieldIndex}_file_mode`}
            className="form-select"
            value={multiple ? 'multiple' : 'single'}
            onChange={(event) => handleMode(event.target.value)}
            disabled={disabled}
          >
            <option value="single">Single</option>
            <option value="multiple">Multiple</option>
          </select>
        </div>
        {multiple && (
          <div className="col-sm-6">
            <Field
              label="Max select"
              name={name('maxSelect')}
              errors={errors}
              className="mb-0"
              help="Maximum number of files."
            >
              <input
                type="number"
                name={name('maxSelect')}
                className="form-control"
                min={2}
                step={1}
                value={maxSelect}
                onChange={(event) => {
                  const parsed = toInt(event.target.value)
                  onChange({ maxSelect: Math.max(2, parsed || 2) })
                }}
                disabled={disabled}
              />
            </Field>
          </div>
        )}
      </div>

      <div className="row g-3">
        <div className="col-sm-6">
          <Field
            label="Max size (bytes per file)"
            name={name('maxSize')}
            errors={errors}
            className="mb-0"
            help="0 = default ~5MB per file."
          >
            <input
              type="number"
              name={name('maxSize')}
              className="form-control"
              min={0}
              step={1}
              value={field.maxSize ?? 0}
              onChange={(event) => onChange({ maxSize: toInt(event.target.value) })}
              placeholder="~5MB (default)"
              disabled={disabled}
            />
          </Field>
        </div>
        <div className="col-sm-6">
          <label className="form-label mb-1" htmlFor={`fields_${fieldIndex}_thumbs`}>
            Thumb sizes
          </label>
          <Field name={name('thumbs')} errors={errors} className="mb-0">
            <TagsInput
              id={`fields_${fieldIndex}_thumbs`}
              name={name('thumbs')}
              value={thumbs}
              onChange={(values) => onChange({ thumbs: values })}
              placeholder="50x50, 480x720"
              disabled={disabled}
            />
          </Field>
        </div>
      </div>
      <div className="form-text mb-3">
        Supported formats: <code>WxH</code> center crop, <code>WxHt</code> top,{' '}
        <code>WxHb</code> bottom, <code>WxHf</code> fit, <code>0xH</code>, <code>Wx0</code>.
        Thumbnails are generated only for image files.
      </div>

      <Field
        label="Allowed mime types"
        name={name('mimeTypes')}
        errors={errors}
        help="Leave empty for no restriction."
        labelExtra={
          <Dropdown
            label="Presets"
            icon="bi-plus-lg"
            items={presetItems}
            disabled={disabled}
            toggleClassName="btn btn-sm btn-outline-secondary dropdown-toggle d-inline-flex align-items-center gap-1"
          />
        }
      >
        <TagsInput
          id={`fields_${fieldIndex}_mimeTypes`}
          name={name('mimeTypes')}
          value={mimeTypes}
          onChange={(values) => onChange({ mimeTypes: values })}
          placeholder="No restriction"
          disabled={disabled}
        />
      </Field>

      <Field errors={errors} name={name('protected')} className="mb-0">
        <Toggle
          label="Protected"
          checked={!!field.protected}
          onChange={(checked) => onChange({ protected: checked })}
          disabled={disabled}
        />
      </Field>
      <div className="form-text">
        Protected files are accessible only with a valid file token or through a custom API rule.
      </div>
    </>
  )
}
