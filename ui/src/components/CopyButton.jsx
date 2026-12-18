import { useEffect, useRef, useState } from 'react'

async function writeClipboard(text) {
  if (navigator.clipboard?.writeText) {
    await navigator.clipboard.writeText(text)
    return
  }
  const textarea = document.createElement('textarea')
  textarea.value = text
  textarea.setAttribute('readonly', '')
  textarea.style.position = 'fixed'
  textarea.style.opacity = '0'
  document.body.appendChild(textarea)
  textarea.select()
  try {
    document.execCommand('copy')
  } finally {
    document.body.removeChild(textarea)
  }
}

export default function CopyButton({
  text,
  value,
  title = 'Copy',
  label,
  className = 'btn btn-sm btn-outline-secondary',
  stopPropagation = true,
  ...rest
}) {
  const [copied, setCopied] = useState(false)
  const timerRef = useRef(null)
  const content = text !== undefined ? text : value

  useEffect(() => {
    return () => {
      if (timerRef.current) clearTimeout(timerRef.current)
    }
  }, [])

  const handleClick = async (event) => {
    if (stopPropagation) {
      event.stopPropagation()
      event.preventDefault()
    }
    const str = typeof content === 'function' ? content() : content
    try {
      await writeClipboard(str == null ? '' : String(str))
      setCopied(true)
      if (timerRef.current) clearTimeout(timerRef.current)
      timerRef.current = setTimeout(() => setCopied(false), 500)
    } catch {
      // clipboard may be blocked by browser permissions
    }
  }

  return (
    <button
      type="button"
      className={className}
      title={copied ? 'Copied' : title}
      aria-label={label || title}
      onClick={handleClick}
      {...rest}
    >
      <i className={`bi ${copied ? 'bi-check2' : 'bi-clipboard'}`} aria-hidden="true" />
      {label && <span className="ms-1">{label}</span>}
    </button>
  )
}
