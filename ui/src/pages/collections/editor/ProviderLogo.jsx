export default function ProviderLogo({ logo, size = 28, alt = '' }) {
  if (!logo) {
    return (
      <i
        className="bi bi-person-badge text-body-secondary fs-4"
        aria-hidden="true"
        style={{ fontSize: size }}
      />
    )
  }
  return (
    <img
      src={`data:image/svg+xml;charset=utf-8,${encodeURIComponent(logo)}`}
      width={size}
      height={size}
      alt={alt}
      style={{ objectFit: 'contain', flex: '0 0 auto' }}
    />
  )
}
