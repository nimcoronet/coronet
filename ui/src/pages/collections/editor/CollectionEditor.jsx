// STUB — replaced by the ui-collections work item.
// Contract: <CollectionEditor show collection onHide onSaved onDeleted />
//   collection: null for "new collection", otherwise the collection model to edit.
//   onSaved(collection) after create/update; onDeleted(collectionId) after delete.
import Offcanvas from '../../../components/Offcanvas.jsx'

export default function CollectionEditor({ show, collection, onHide }) {
  return (
    <Offcanvas show={show} onHide={onHide} title={collection ? `Edit ${collection.name}` : 'New collection'}>
      <p className="text-body-secondary">Collection editor coming soon.</p>
    </Offcanvas>
  )
}
