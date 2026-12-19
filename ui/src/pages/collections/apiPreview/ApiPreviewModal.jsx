import { useRef, useState } from 'react'
import Modal from '../../../components/Modal.jsx'
import DocsList from './docsList.jsx'
import DocsView from './docsView.jsx'
import DocsCreate from './docsCreate.jsx'
import DocsUpdate from './docsUpdate.jsx'
import DocsDelete from './docsDelete.jsx'
import DocsRealtime from './docsRealtime.jsx'
import DocsBatch from './docsBatch.jsx'
import DocsListAuthMethods from './docsListAuthMethods.jsx'
import DocsAuthWithPassword from './docsAuthWithPassword.jsx'
import DocsAuthWithOAuth2 from './docsAuthWithOAuth2.jsx'
import DocsAuthWithOTP from './docsAuthWithOTP.jsx'
import DocsAuthRefresh from './docsAuthRefresh.jsx'
import DocsVerification from './docsVerification.jsx'
import DocsPasswordReset from './docsPasswordReset.jsx'
import DocsEmailChange from './docsEmailChange.jsx'
import './apiPreview.css'

const DOC_COMPONENTS = {
  'List/Search': DocsList,
  View: DocsView,
  Create: DocsCreate,
  Update: DocsUpdate,
  Delete: DocsDelete,
  Realtime: DocsRealtime,
  Batch: DocsBatch,
  'List auth methods': DocsListAuthMethods,
  'Auth with password': DocsAuthWithPassword,
  'Auth with OAuth2': DocsAuthWithOAuth2,
  'Auth with OTP': DocsAuthWithOTP,
  'Auth refresh': DocsAuthRefresh,
  Verification: DocsVerification,
  'Password reset': DocsPasswordReset,
  'Email change': DocsEmailChange,
}

function buildTabs(collection) {
  const tabs = [
    { key: 'List/Search', disabled: false },
    { key: 'View', disabled: false },
  ]

  if (collection.type !== 'view') {
    tabs.push(
      { key: 'Create', disabled: false },
      { key: 'Update', disabled: false },
      { key: 'Delete', disabled: false },
      { key: 'Realtime', disabled: false },
      { key: 'Batch', disabled: false },
    )
  }

  if (collection.type === 'auth') {
    tabs.push({ key: '__auth_separator', separator: true })
    tabs.push({ key: 'List auth methods', disabled: false })
    tabs.push({
      key: 'Auth with password',
      disabled: !collection.passwordAuth?.enabled,
    })
    if (collection.name !== '_superusers') {
      tabs.push({
        key: 'Auth with OAuth2',
        disabled: !collection.oauth2?.enabled,
      })
    }
    tabs.push({
      key: 'Auth with OTP',
      disabled: !collection.otp?.enabled,
    })
    tabs.push({ key: 'Auth refresh', disabled: false })
    if (collection.name !== '_superusers') {
      tabs.push({ key: 'Verification', disabled: false })
    }
    tabs.push({ key: 'Password reset', disabled: false })
    tabs.push({ key: 'Email change', disabled: false })
  }

  return tabs
}

export default function ApiPreviewModal({ show = false, onHide, collection }) {
  const [activeTab, setActiveTab] = useState('List/Search')
  const contentRef = useRef(null)

  if (!collection) return null

  const tabs = buildTabs(collection)
  const activeDefinition = tabs.find(
    (tab) => !tab.separator && tab.key === activeTab && !tab.disabled,
  )
  const currentKey = activeDefinition ? activeDefinition.key : 'List/Search'
  const ActiveDoc = DOC_COMPONENTS[currentKey] || DocsList

  const selectTab = (key) => {
    const definition = tabs.find((tab) => !tab.separator && tab.key === key)
    if (!definition || definition.disabled) return
    setActiveTab(key)
    if (contentRef.current) contentRef.current.scrollTop = 0
  }

  return (
    <Modal
      show={show}
      onHide={onHide}
      closeButton={false}
      bodyClassName="p-0"
      className="nb-api-preview-dialog"
    >
      <div className="nb-api-preview d-flex">
        <aside className="nb-api-sidebar border-end bg-body-tertiary p-2">
          <nav className="nav flex-column gap-1" aria-label="API endpoints">
            {tabs.map((tab) =>
              tab.separator ? (
                <hr key={tab.key} className="my-2" />
              ) : (
                <button
                  key={tab.key}
                  type="button"
                  className={`btn btn-sm text-start nb-api-tab ${
                    currentKey === tab.key ? 'active' : ''
                  }`}
                  disabled={tab.disabled}
                  title={tab.disabled ? 'Not enabled for the collection' : undefined}
                  onClick={() => selectTab(tab.key)}
                >
                  {tab.key}
                </button>
              ),
            )}
          </nav>
        </aside>

        <div className="nb-api-content flex-grow-1 d-flex flex-column min-w-0">
          <header className="d-flex align-items-center gap-2 px-3 py-2 border-bottom">
            <h6 className="mb-0 text-truncate">
              {currentKey} ({collection.name})
            </h6>
            <button
              type="button"
              className="btn-close ms-auto"
              aria-label="Close"
              onClick={onHide}
            />
          </header>
          <div ref={contentRef} className="nb-api-content-body flex-grow-1 p-3">
            <ActiveDoc collection={collection} />
          </div>
        </div>
      </div>
    </Modal>
  )
}
