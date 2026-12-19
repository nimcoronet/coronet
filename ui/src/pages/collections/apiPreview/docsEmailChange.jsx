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

export default function DocsEmailChange({ collection }) {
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

        await pb.collection('${name}').authWithPassword(
          'test@example.com',
          '1234567890'
        );

        await pb.collection('${name}').requestEmailChange('new@example.com');

        // ---
        // (optional) in your custom confirmation page:
        // ---

        // note: all previous user auth tokens will be invalidated
        // (and the user will be marked as verified if not already)
        await pb.collection('${name}').confirmEmailChange(
            'EMAIL_CHANGE_TOKEN',
            'YOUR_PASSWORD',
        );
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

        await pb.collection('${name}').authWithPassword(
          'test@example.com',
          '1234567890'
        );

        await pb.collection('${name}').requestEmailChange('new@example.com');

        // ---
        // (optional) in your custom confirmation page:
        // ---

        // note: all previous user auth tokens will be invalidated
        // (and the user will be marked as verified if not already)
        await pb.collection('${name}').confirmEmailChange(
          'EMAIL_CHANGE_TOKEN',
          'YOUR_PASSWORD',
        );
      `,
      footnote: <SdkDocsLink sdk="dart" />,
    },
    {
      title: 'curl',
      language: 'bash',
      value: `
        # Request email change
        curl -X POST \\
          -H 'Authorization:TOKEN' \\
          -H 'Content-Type:application/json' \\
          -d '{ "newEmail":"..." }' \\
          '${baseURL}/api/collections/${name}/request-email-change'

        # Confirm email change
        #
        # note: all previous user auth tokens will be invalidated
        # (and the user will be marked as verified if not already)
        curl -X POST \\
          -H 'Content-Type:application/json' \\
          -d '{ "token":"...", "password":"" }' \\
          '${baseURL}/api/collections/${name}/confirm-email-change'
      `,
    },
  ]

  return (
    <div>
      <p>Sends {name} email change request.</p>
      <p>
        On successful email change all previously issued auth tokens for the specific record will be
        invalidated (and the user will be marked as verified if not already).
      </p>
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <ActionTabs
        tabs={[
          {
            title: 'Request email change',
            content: <RequestEmailChange collection={collection} />,
          },
          {
            title: 'Confirm email change',
            content: <ConfirmEmailChange collection={collection} />,
          },
        ]}
      />
    </div>
  )
}

function RequestEmailChange({ collection }) {
  const name = collection.name
  const responses = [
    { title: 204, value: 'null' },
    {
      title: 400,
      value: errorJson(400, 'An error occurred while validating the submitted data.', {
        newEmail: {
          code: 'validation_required',
          message: 'Missing required value.',
        },
      }),
    },
    {
      title: 401,
      value: errorJson(
        401,
        'The request requires valid record authorization token to be set.',
      ),
    },
    {
      title: 403,
      value: errorJson(
        403,
        'The authorized record model is not allowed to perform this action.',
      ),
    },
  ]

  const bodyRows = [
    {
      name: (
        <>
          <span className="font-monospace">newEmail</span>{' '}
          <em className="text-body-secondary fw-normal">(required)</em>
        </>
      ),
      type: 'String',
      description: 'The new email address to send the change email request.',
    },
  ]

  return (
    <>
      <SectionTitle>API details</SectionTitle>
      <ApiAlert
        method="POST"
        path={`/api/collections/${name}/request-email-change`}
        extra={
          <>
            Requires
            <br />
            Authorization:TOKEN header
          </>
        }
      />
      <ParamTable label="Body params" rows={bodyRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </>
  )
}

function ConfirmEmailChange({ collection }) {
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
      description: 'The token from the change email request email.',
    },
    {
      name: (
        <>
          <span className="font-monospace">password</span>{' '}
          <em className="text-body-secondary fw-normal">(required)</em>
        </>
      ),
      type: 'String',
      description: 'The account password to confirm the email change.',
    },
  ]

  return (
    <>
      <SectionTitle>API details</SectionTitle>
      <ApiAlert method="POST" path={`/api/collections/${name}/confirm-email-change`} />
      <ParamTable label="Body params" rows={bodyRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </>
  )
}
