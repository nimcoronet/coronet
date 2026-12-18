import { Fragment, cloneElement, createContext, isValidElement, useContext } from 'react'
import { resolveError } from '../pb.js'

const FieldErrorsContext = createContext(null)

export function useErrors() {
  return useContext(FieldErrorsContext)
}

function enhanceChildren(node, invalid, inputId) {
  if (Array.isArray(node)) {
    return node.map((child, index) => {
      const enhanced = enhanceChildren(child, invalid, inputId)
      if (isValidElement(enhanced) && enhanced.key == null) {
        return cloneElement(enhanced, {
          key: isValidElement(child) && child.key != null ? child.key : `nb-field-${index}`,
        })
      }
      return enhanced
    })
  }
  if (!isValidElement(node)) return node

  if (node.type === Fragment) {
    return (
      <Fragment>
        {enhanceChildren(node.props.children, invalid, inputId)}
      </Fragment>
    )
  }

  if (typeof node.type === 'string') {
    const props = { ...node.props }
    if (['input', 'select', 'textarea'].includes(node.type)) {
      if (invalid) {
        props.className = [props.className, 'is-invalid'].filter(Boolean).join(' ')
      }
      if (!props.id && inputId) props.id = inputId
    }
    if (props.children != null) {
      props.children = enhanceChildren(props.children, invalid, inputId)
    }
    return cloneElement(node, props)
  }

  return node
}

export default function Field({
  label,
  name,
  errors,
  help,
  children,
  className = '',
  labelExtra,
  id,
}) {
  const ctxErrors = useErrors()
  const errorSource = errors ?? ctxErrors
  const error = errorSource && name ? resolveError(errorSource, name) : ''
  const inputId = id || (name ? `${String(name).replace(/[^a-zA-Z0-9_-]/g, '_')}` : undefined)
  const content = enhanceChildren(children, !!error, inputId)

  return (
    <div className={`mb-3 ${className}`}>
      <FieldErrorsContext.Provider value={errorSource || null}>
        {(label || labelExtra) && (
          <div className="d-flex align-items-center justify-content-between mb-1">
            {label ? (
              <label className="form-label mb-0" htmlFor={inputId}>
                {label}
              </label>
            ) : (
              <span />
            )}
            {labelExtra}
          </div>
        )}
        {content}
        {error ? (
          <div className="invalid-feedback d-block nb-field-error">{error}</div>
        ) : null}
        {help ? <div className="form-text">{help}</div> : null}
      </FieldErrorsContext.Provider>
    </div>
  )
}
