import {
  ApiAlert,
  CodeTabs,
  ExpandInfo,
  FieldsInfo,
  ParamTable,
  ResponseTabs,
  SdkDocsLink,
  SectionTitle,
} from './components.jsx'
import {
  DOC_LINKS,
  errorJson,
  fieldDocType,
  fullDummyPayload,
  getApiExampleURL,
  getDummyRecord,
  primitivesDummyPayload,
  replaceDummyPayloadPlaceholder,
} from './docsUtils.js'

export default function DocsUpdate({ collection }) {
  const baseURL = getApiExampleURL()
  const isSuperusersOnly = collection.updateRule === null
  const isAuth = collection.type === 'auth'
  const name = collection.name
  const fields = collection.fields || []

  const excludedTableFields = isAuth
    ? ['id', 'password', 'verified', 'email', 'emailVisibility']
    : ['id']
  const tableFields = fields.filter(
    (field) =>
      !field.hidden && field.type !== 'autodate' && !excludedTableFields.includes(field.name),
  )

  const responses = [
    {
      title: 200,
      value: JSON.stringify(getDummyRecord(collection), null, 2),
    },
    {
      title: 400,
      value: errorJson(400, 'Failed to create record.', {
        [tableFields.find((field) => !field.primaryKey)?.name || 'someField']: {
          code: 'validation_required',
          message: 'Missing required value.',
        },
      }),
    },
  ]
  if (isSuperusersOnly) {
    responses.push({
      title: 403,
      value: errorJson(403, 'Only superusers can perform this action.'),
    })
  }
  responses.push({
    title: 404,
    value: errorJson(404, "The requested resource wasn't found."),
  })

  const jsBody = replaceDummyPayloadPlaceholder(
    JSON.stringify(fullDummyPayload(collection, true), null, 2),
  )
  const dartBody = JSON.stringify(primitivesDummyPayload(collection, true), null, 2)

  const tabs = [
    {
      title: 'JS SDK',
      language: 'js',
      value:
        `
import PocketBase from 'pocketbase';

const pb = new PocketBase('${baseURL}');

...

// example update body
const body = ${jsBody};

const record = await pb.collection('${name}').update('RECORD_ID', body);
`,
      footnote: <SdkDocsLink sdk="js" />,
    },
    {
      title: 'Dart SDK',
      language: 'dart',
      value: `
import 'package:pocketbase/pocketbase.dart';

final pb = PocketBase('${baseURL}');

...

// example update body
final body = <String, dynamic>${dartBody};

final record = await pb.collection('${name}').update(
  'RECORD_ID',
  body: body,
  files: [],
);
`,
      footnote: <SdkDocsLink sdk="dart" />,
    },
    {
      title: 'curl',
      language: 'bash',
      value: `
        curl -X PATCH \\
          -H 'Authorization:TOKEN' \\
          -H 'Content-Type:application/json' \\
          -d '{ ... }' \\
          '${baseURL}/api/collections/${name}/records/RECORD_ID'
      `,
    },
  ]

  const pathRows = [
    {
      name: 'id',
      type: 'String',
      description: 'ID of the record to update.',
    },
  ]

  const bodyRows = tableFields.map((field) => ({
    key: field.id || field.name,
    name: (
      <>
        <span className="font-monospace">{field.name}</span>
        <em className="text-body-secondary fw-normal">
          {field.required && !field.autogeneratePattern ? ' (required)' : ' (optional)'}
        </em>
      </>
    ),
    type: fieldDocType(field),
    description: (
      <>
        <code>{field.type}</code> field type value.
        <br />
        <small className="text-body-secondary">
          For more details you could check the{' '}
          <a href={DOC_LINKS.fields} target="_blank" rel="noopener noreferrer">
            Fields docs
          </a>
          .
        </small>
      </>
    ),
  }))

  const queryRows = [
    {
      name: 'expand',
      type: 'String',
      description: <ExpandInfo />,
    },
    {
      name: 'fields',
      type: 'String',
      description: <FieldsInfo />,
    },
  ]

  return (
    <div>
      <p>Updates an existing {name} record.</p>
      <p>
        Body parameters could be sent as <code>application/json</code> or{' '}
        <code>multipart/form-data</code>.
      </p>
      <p>
        File upload is supported only via <code>multipart/form-data</code>. For more info and
        examples you could check the detailed{' '}
        <a href={DOC_LINKS.fileUpload} target="_blank" rel="noopener noreferrer">
          Files upload and handling docs
        </a>
        .
      </p>
      <p>
        <em>
          Note that in case of a password change all previously issued tokens for the current
          record will be automatically invalidated and if you want your user to remain signed in you
          need to reauthenticate manually after the update call.
        </em>
      </p>
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <SectionTitle>API details</SectionTitle>
      <ApiAlert
        method="PATCH"
        path={
          <>
            /api/collections/{name}/records/<strong>:id</strong>
          </>
        }
        extra={isSuperusersOnly ? 'Requires superuser Authorization:TOKEN header' : null}
      />
      <ParamTable label="Path params" rows={pathRows} />
      <ParamTable label="Body params" rows={bodyRows} />
      <ParamTable label="?query params" rows={queryRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </div>
  )
}
