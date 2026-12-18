import CopyButton from './CopyButton.jsx'

export default function CodeBlock({
  code,
  language,
  className = '',
  title,
  maxHeight,
}) {
  const text = typeof code === 'string' ? code : JSON.stringify(code ?? null, null, 2)
  return (
    <div className={`nb-codeblock ${className}`}>
      <div className="nb-codeblock-actions">
        <CopyButton text={text} title="Copy code" className="btn btn-sm btn-outline-secondary" />
      </div>
      {title && (
        <div className="px-3 pt-2 pb-1 small text-body-secondary fw-semibold border-bottom">
          {title}
        </div>
      )}
      <pre style={maxHeight ? { maxHeight } : undefined}>
        <code className={language ? `language-${language}` : undefined}>{text}</code>
      </pre>
    </div>
  )
}
