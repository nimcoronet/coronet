import {
  ActionTabs,
  ApiAlert,
  CodeTabs,
  ParamTable,
  ResponseTabs,
  SdkDocsLink,
  SectionTitle,
} from './components.jsx'
import { errorJson, getApiExampleURL } from './docsUtils.js'

export default function DocsVerification({ collection }) {
  const baseURL = getApiExampleURL()
  const name = collection.name

  const tabs = [
    {
      title: 'JS SDK',
      language: 'js',
      value: `
        import PocketBase from 'pocketbase';

        const pb = new PocketBase('${baseURL}');

        ...

        await pb.collection('${name}').requestVerification('test@example.com');

        // ---
        // (optional) in your custom confirmation page:
        // ---

        await pb.collection('${name}').confirmVerification('VERIFICATION_TOKEN');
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

        await pb.collection('${name}').requestVerification('test@example.com');

        // ---
        // (optional) in your custom confirmation page:
        // ---

        await pb.collection('${name}').confirmVerification('VERIFICATION_TOKEN');
      `,
      footnote: <SdkDocsLink sdk="dart" />,
    },
    {
      title: 'curl',
      language: 'bash',
      value: `
        # Request verification
        curl -X POST \\
          -H 'Content-Type:application/json' \\
          -d '{ "email":"..." }' \\
          '${baseURL}/api/collections/${name}/request-verification'

        # Confirm verification
        curl -X POST \\
          -H 'Content-Type:application/json' \\
          -d '{ "token":"..." }' \\
          '${baseURL}/api/collections/${name}/confirm-verification'
      `,
    },
  ]

  return (
    <div>
      <p>Sends {name} account verification request.</p>
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <ActionTabs
        tabs={[
          {
            title: 'Request verification',
            content: <RequestVerification collection={collection} />,
          },
          {
            title: 'Confirm verification',
            content: <ConfirmVerification collection={collection} />,
          },
        ]}
      />
    </div>
  )
}

function RequestVerification({ collection }) {
  const name = collection.name
  const responses = [
    { title: 204, value: 'null' },
    {
      title: 400,
      value: errorJson(400, 'An error occurred while validating the submitted data.', {
        email: {
          code: 'validation_required',
          message: 'Missing required value.',
        },
      }),
    },
  ]

  const bodyRows = [
    {
      name: (
        <>
          <span className="font-monospace">email</span>{' '}
          <em className="text-body-secondary fw-normal">(required)</em>
        </>
      ),
      type: 'String',
      description: 'The auth record email address to send the verification request (if exists).',
    },
  ]

  return (
    <>
      <SectionTitle>API details</SectionTitle>
      <ApiAlert method="POST" path={`/api/collections/${name}/request-verification`} />
      <ParamTable label="Body params" rows={bodyRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </>
  )
}

function ConfirmVerification({ collection }) {
  const name = collection.name
  const responses = [
    { title: 204, value: 'null' },
    {
      title: 400,
      value: errorJson(400, 'An error occurred while validating the submitted data.', {
        token: {
          code: 'validation_required',
          message: 'Missing required value.',
        },
      }),
    },
  ]

  const bodyRows = [
    {
      name: (
        <>
          <span className="font-monospace">token</span>{' '}
          <em className="text-body-secondary fw-normal">(required)</em>
        </>
      ),
      type: 'String',
      description: 'The token from the verification request email.',
    },
  ]

  return (
    <>
      <SectionTitle>API details</SectionTitle>
      <ApiAlert method="POST" path={`/api/collections/${name}/confirm-verification`} />
      <ParamTable label="Body params" rows={bodyRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </>
  )
}
