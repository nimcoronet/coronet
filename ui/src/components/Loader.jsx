export default function Loader({ text, size = '', className = '', fullPage = false }) {
  return (
    <div
      className={`d-flex flex-column align-items-center justify-content-center gap-2 ${
        fullPage ? 'py-5 my-5' : 'py-3'
      } ${className}`}
      role="status"
    >
      <div
        className={`spinner-border text-primary ${size === 'sm' ? 'spinner-border-sm' : ''}`}
        aria-hidden="true"
      />
      {text ? (
        <span className="text-body-secondary small">{text}</span>
      ) : (
        <span className="visually-hidden">Loading...</span>
      )}
    </div>
  )
}
