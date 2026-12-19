import { useState } from 'react'
import CodeBlock from '../../../components/CodeBlock.jsx'
import { DOC_LINKS, dedent } from './docsUtils.js'

const METHOD_COLORS = {
  GET: 'info',
  POST: 'success',
  PATCH: 'warning',
  DELETE: 'danger',
}

export function SdkDocsLink({ sdk }) {
  const isJs = sdk === 'js'
  return (
    <div className="text-end mt-1 small">
      <a
        href={isJs ? DOC_LINKS.jsSdk : DOC_LINKS.dartSdk}
        target="_blank"
        rel="noopener noreferrer"
      >
        {isJs ? 'JS SDK docs' : 'Dart SDK docs'}
      </a>
    </div>
  )
}

export function CodeTabs({ tabs = [], historyKey, className = '' }) {
  const [chosenTitle, setChosenTitle] = useState(() => {
    if (historyKey) {
      try {
        const saved = localStorage.getItem(historyKey)
        if (saved && tabs.some((tab) => tab.title === saved)) return saved
      } catch {
        // ignore storage failures
      }
    }
    return tabs[0]?.title ?? ''
  })

  if (!tabs.length) return null

  const active = tabs.find((tab) => tab.title === chosenTitle) || tabs[0]

  const select = (title) => {
    setChosenTitle(title)
    if (historyKey) {
      try {
        localStorage.setItem(historyKey, title)
      } catch {
        // ignore storage failures
      }
    }
  }

  return (
    <div className={`nb-api-code-tabs ${className}`}>
      <ul className="nav nav-tabs nb-api-subtabs mb-2" role="tablist">
        {tabs.map((tab) => (
          <li className="nav-item" role="presentation" key={tab.title}>
            <button
              type="button"
              role="tab"
              aria-selected={active?.title === tab.title}
              className={`nav-link ${active?.title === tab.title ? 'active' : ''}`}
              onClick={() => select(tab.title)}
            >
              {tab.title}
            </button>
          </li>
        ))}
      </ul>
      {active && (
        <>
          <CodeBlock code={dedent(active.value)} language={active.language} />
          {active.footnote}
        </>
      )}
    </div>
  )
}

export function ResponseTabs({ responses = [] }) {
  const tabs = responses.map((response) => ({
    title: String(response.title),
    value:
      typeof response.value === 'string'
        ? response.value
        : JSON.stringify(response.value ?? null, null, 2),
    language: response.language || 'json',
  }))
  return <CodeTabs tabs={tabs} />
}

export function ApiAlert({ method, path, color, extra }) {
  const tone = color || METHOD_COLORS[method] || 'secondary'
  return (
    <div className={`alert alert-${tone} nb-api-alert d-flex align-items-center gap-2 flex-wrap`}>
      <span className={`badge text-bg-${tone} nb-api-method`}>{method}</span>
      <span className="nb-api-path flex-grow-1">{path}</span>
      {extra && <small className="text-body-secondary nb-api-extra text-end">{extra}</small>}
    </div>
  )
}

export function ParamTable({ label, rows = [] }) {
  if (!rows.length) return null
  return (
    <div className="table-responsive">
      <table className="table table-sm align-top nb-api-table">
        <thead>
          <tr>
            <th className="nb-api-first-col">{label}</th>
            <th>Type</th>
            <th>Description</th>
          </tr>
        </thead>
        <tbody>
          {rows.map((row, index) =>
            row.section ? (
              <tr key={`section-${index}`}>
                <th colSpan={3} className="nb-api-section-row">
                  {row.section}
                </th>
              </tr>
            ) : (
              <tr key={row.key || `${row.name}-${index}`}>
                <td className="nb-api-first-col">{row.name}</td>
                <td>
                  {row.type ? (
                    <span className="badge text-bg-light border text-body fw-normal">
                      {row.type}
                    </span>
                  ) : null}
                </td>
                <td>{row.description}</td>
              </tr>
            ),
          )}
        </tbody>
      </table>
    </div>
  )
}

export function SectionTitle({ children }) {
  return <div className="fw-bold nb-api-section-title mt-4 mb-2">{children}</div>
}

export function ExpandInfo() {
  return (
    <div>
      <p className="mb-2">Auto expand record relations. For example:</p>
      <CodeBlock code="?expand=relField1,relField2.subRelField" />
      <p className="mb-2 mt-2">
        Supports up to 6-levels depth nested relations expansion.
        <br />
        The expanded relations will be appended to each individual record under the{' '}
        <code>expand</code> property (eg.{' '}
        <code>{'"expand": {"relField1": {...}, ...}'}</code>).
      </p>
      <p className="mb-0">
        Only the relations to which the request user has permissions to <strong>view</strong> will be
        expanded.
      </p>
    </div>
  )
}

export function FieldsInfo() {
  return (
    <div>
      <p className="mb-2">
        Comma separated string of the fields to return in the JSON response (by default returns all
        fields). For example:
      </p>
      <CodeBlock
        code={
          '// return all root level fields and only\n// "relField.someField" from expand\n?fields=*,expand.relField.someField'
        }
      />
      <p className="mb-2 mt-2">
        Use <code>*</code> to target all keys from the specific depth level.
      </p>
      <p className="mb-2">In addition, the following field modifiers are also supported:</p>
      <ul className="mb-0">
        <li>
          <code>:excerpt(maxLength, withEllipsis?)</code>
          <br />
          Returns a short plain text version of the field string value. Ex.:{' '}
          <code>?fields=*,someTextField:excerpt(200,true)</code>
        </li>
      </ul>
    </div>
  )
}

const FILTER_OPERATORS = [
  { op: '=', label: 'Equal' },
  { op: '!=', label: 'Not equal' },
  { op: '>', label: 'Greater than' },
  { op: '>=', label: 'Greater than or equal' },
  { op: '<', label: 'Less than' },
  { op: '<=', label: 'Less than or equal' },
  { op: '~', label: 'Like/Contains', likeHint: true },
  { op: '!~', label: 'NOT Like/Contains', likeHint: true },
  { op: '?=', label: 'Equal', any: true },
  { op: '?!=', label: 'Not equal', any: true },
  { op: '?>', label: 'Greater than', any: true },
  { op: '?>=', label: 'Greater than or equal', any: true },
  { op: '?<', label: 'Less than', any: true },
  { op: '?<=', label: 'Less than or equal', any: true },
  { op: '?~', label: 'Like/Contains', likeHint: true, any: true },
  { op: '?!~', label: 'NOT Like/Contains', likeHint: true, any: true },
]

export function FilterSyntax() {
  const [show, setShow] = useState(false)
  return (
    <div className="mt-2">
      <button
        type="button"
        className="btn btn-sm btn-outline-secondary"
        onClick={() => setShow((value) => !value)}
      >
        {show ? 'Hide details' : 'Show details'}
      </button>
      {show && (
        <div className="mt-2">
          <p className="mb-2">
            The filter syntax follows the format{' '}
            <code>
              <span className="text-success">OPERAND</span>
              <span className="text-danger"> OPERATOR </span>
              <span className="text-success">OPERAND</span>
            </code>
            , where:
          </p>
          <ul className="mb-0">
            <li>
              <span className="text-success font-monospace">OPERAND</span> could be any of the above
              field literal, function, string (single or double quoted), number, null, true, false
            </li>
            <li>
              <span className="text-danger font-monospace">OPERATOR</span> is one of:
              <ul className="mt-2">
                {FILTER_OPERATORS.map((operator) => (
                  <li key={operator.op}>
                    <code className="nb-filter-op">{operator.op}</code>{' '}
                    {operator.any && (
                      <span className="text-body-secondary">Any/At-least-one-of </span>
                    )}
                    {operator.label}
                    {operator.likeHint && (
                      <div className="small text-body-secondary fst-italic">
                        (auto wraps the right string OPERAND in a "%" for wildcard match if not
                        explicitly set)
                      </div>
                    )}
                  </li>
                ))}
              </ul>
            </li>
          </ul>
          <p className="mb-0 mt-2">
            To group and combine several expressions you could use brackets <code>(...)</code>,{' '}
            <code>&amp;&amp;</code>, (AND) and <code>||</code> (OR) tokens.
          </p>
        </div>
      )}
    </div>
  )
}

export function ActionTabs({ tabs = [] }) {
  const [activeIndex, setActiveIndex] = useState(0)
  const current = tabs[activeIndex] || tabs[0]
  return (
    <>
      <div className="d-flex gap-2 my-3 flex-wrap">
        {tabs.map((tab, index) => (
          <button
            key={tab.title}
            type="button"
            className={`btn btn-sm flex-fill ${
              index === activeIndex ? 'btn-primary' : 'btn-outline-secondary'
            }`}
            onClick={() => setActiveIndex(index)}
          >
            {tab.title}
          </button>
        ))}
      </div>
      {current?.content}
    </>
  )
}
