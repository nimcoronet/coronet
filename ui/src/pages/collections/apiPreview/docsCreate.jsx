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

export default function DocsCreate({ collection }) {
  const baseURL = getApiExampleURL()
  const isSuperusersOnly = collection.createRule === null
  const isAuth = collection.type === 'auth'
  const name = collection.name
  const fields = collection.fields || []

  const excludedTableFields = isAuth ? ['password', 'verified', 'email', 'emailVisibility'] : []
  const tableFields = fields.filter(
    (field) =>
      !field.hidden && field.type !== 'autodate' && !excludedTableFields.includes(field.name),
  )
  const emailField = fields.find((field) => field.name === 'email')
  const emailVisibilityField = fields.find((field) => field.name === 'emailVisibility')

  const responses = [
    {
      title: 200,
      value: JSON.stringify(getDummyRecord(collection), null, 2),
    },
    {
      title: 400,
      value: errorJson(400, 'Failed to create record.', {
        [isAuth
          ? 'email'
          : tableFields.find((field) => !field.primaryKey)?.name || 'someField']: {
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

  const jsBody = replaceDummyPayloadPlaceholder(
    JSON.stringify(fullDummyPayload(collection), null, 2),
  )
  const dartBody = JSON.stringify(primitivesDummyPayload(collection), null, 2)

  const tabs = [
    {
      title: 'JS SDK',
      language: 'js',
      value:
        `
import PocketBase from 'pocketbase';

const pb = new PocketBase('${baseURL}');

...

// example create body
const body = ${jsBody};

const record = await pb.collection('${name}').create(body);
` +
        (isAuth
          ? `
// (optional) send an email verification request
await pb.collection('${name}').requestVerification(record.email);
`
          : ''),
      footnote: <SdkDocsLink sdk="js" />,
    },
    {
      title: 'Dart SDK',
      language: 'dart',
      value:
        `
import 'package:pocketbase/pocketbase.dart';

final pb = PocketBase('${baseURL}');

...

// example create body
final body = <String, dynamic>${dartBody};

final record = await pb.collection('${name}').create(body: body, files: []);
` +
        (isAuth
          ? `
// (optional) send an email verification request
await pb.collection('${name}').requestVerification(
    record.get<String>('email'),
);
`
          : ''),
      footnote: <SdkDocsLink sdk="dart" />,
    },
    {
      title: 'curl',
      language: 'bash',
      value:
        `
curl -X POST \\
  -H 'Authorization:TOKEN' \\
  -H 'Content-Type:application/json' \\
  -d '{ ... }' \\
  '${baseURL}/api/collections/${name}/records'
` +
        (isAuth
          ? `
# (optional) send an email verification request
curl -X POST \\
  -H 'Content-Type:application/json' \\
  -d '{ "email":"test@example.com" }' \\
  '${baseURL}/api/collections/${name}/request-verification'
`
          : ''),
    },
  ]

  const bodyRows = []
  if (isAuth) {
    bodyRows.push(
      { key: 'auth-section', section: 'Auth specific fields' },
      {
        key: 'auth-email',
        name: (
          <>
            <span className="font-monospace">email</span>{' '}
            <em className="text-body-secondary fw-normal">
              {emailField?.required ? '(required)' : '(optional)'}
            </em>
          </>
        ),
        type: 'String',
        description: 'Auth record email address.',
      },
      {
        key: 'auth-email-visibility',
        name: (
          <>
            <span className="font-monospace">emailVisibility</span>{' '}
            <em className="text-body-secondary fw-normal">
              {emailVisibilityField?.required ? '(required)' : '(optional)'}
            </em>
          </>
        ),
        type: 'Boolean',
        description: (
          <>
            Whether to show/hide the auth record email when fetching the record data.
            <br />
            Superusers and the owner of the record always have access to the email address.
          </>
        ),
      },
      {
        key: 'auth-password',
        name: (
          <>
            <span className="font-monospace">password</span>{' '}
            <em className="text-body-secondary fw-normal">(required)</em>
          </>
        ),
        type: 'String',
        description: 'Auth record password.',
      },
      {
        key: 'auth-password-confirm',
        name: (
          <>
            <span className="font-monospace">passwordConfirm</span>{' '}
            <em className="text-body-secondary fw-normal">(required)</em>
          </>
        ),
        type: 'String',
        description: 'Auth record password confirmation.',
      },
      {
        key: 'auth-verified',
        name: (
          <>
            <span className="font-monospace">verified</span>{' '}
            <em className="text-body-secondary fw-normal">(optional)</em>
          </>
        ),
        type: 'String',
        description: (
          <>
            <p className="mb-1">Indicates whether the auth record is verified or not.</p>
            <p className="mb-0">
              This field can be set only by superusers or auth records with &quot;Manage&quot;
              access.
            </p>
          </>
        ),
      },
      { key: 'other-section', section: 'Other fields' },
    )
  }

  for (const field of tableFields) {
    bodyRows.push({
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
    })
  }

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
      <p>Creates a new {name} record.</p>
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
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <SectionTitle>API details</SectionTitle>
      <ApiAlert
        method="POST"
        path={`/api/collections/${name}/records`}
        extra={isSuperusersOnly ? 'Requires superuser Authorization:TOKEN header' : null}
      />
      <ParamTable label="Body params" rows={bodyRows} />
      <ParamTable label="?query params" rows={queryRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </div>
  )
}
