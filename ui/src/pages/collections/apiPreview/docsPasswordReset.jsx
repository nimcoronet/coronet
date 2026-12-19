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

export default function DocsPasswordReset({ collection }) {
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

        await pb.collection('${name}').requestPasswordReset('test@example.com');

        // ---
        // (optional) in your custom confirmation page:
        // ---

        // note: all previous user auth tokens will be invalidated
        // (and the user will be marked as verified if not already)
        await pb.collection('${name}').confirmPasswordReset(
            'RESET_TOKEN',
            'NEW_PASSWORD',
            'NEW_PASSWORD_CONFIRM',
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

        await pb.collection('${name}').requestPasswordReset('test@example.com');

        // ---
        // (optional) in your custom confirmation page:
        // ---

        // note: all previous user auth tokens will be invalidated
        // (and the user will be marked as verified if not already)
        await pb.collection('${name}').confirmPasswordReset(
          'RESET_TOKEN',
          'NEW_PASSWORD',
          'NEW_PASSWORD_CONFIRM',
        );
      `,
      footnote: <SdkDocsLink sdk="dart" />,
    },
    {
      title: 'curl',
      language: 'bash',
      value: `
        # Request password reset
        curl -X POST \\
          -H 'Content-Type:application/json' \\
          -d '{ "email":"..." }' \\
          '${baseURL}/api/collections/${name}/request-password-reset'

        # Confirm password reset
        #
        # note: all previous user auth tokens will be invalidated
        # (and the user will be marked as verified if not already)
        curl -X POST \\
          -H 'Content-Type:application/json' \\
          -d '{ "token":"...", "password":"", "passwordConfirm":"" }' \\
          '${baseURL}/api/collections/${name}/confirm-password-reset'
      `,
    },
  ]

  return (
    <div>
      <p>Sends {name} password reset email request.</p>
      <p>
        On successful password reset all previously issued auth tokens for the specific record will
        be invalidated (and the user will be marked as verified if not already).
      </p>
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <ActionTabs
        tabs={[
          {
            title: 'Request password reset',
            content: <RequestPasswordReset collection={collection} />,
          },
          {
            title: 'Confirm password reset',
            content: <ConfirmPasswordReset collection={collection} />,
          },
        ]}
      />
    </div>
  )
}

function RequestPasswordReset({ collection }) {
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
      description:
        'The auth record email address to send the password reset request (if exists).',
    },
  ]

  return (
    <>
      <SectionTitle>API details</SectionTitle>
      <ApiAlert method="POST" path={`/api/collections/${name}/request-password-reset`} />
      <ParamTable label="Body params" rows={bodyRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </>
  )
}

function ConfirmPasswordReset({ collection }) {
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
      description: 'The token from the password reset request email.',
    },
    {
      name: (
        <>
          <span className="font-monospace">password</span>{' '}
          <em className="text-body-secondary fw-normal">(required)</em>
        </>
      ),
      type: 'String',
      description: 'The new password to set.',
    },
    {
      name: (
        <>
          <span className="font-monospace">passwordConfirm</span>{' '}
          <em className="text-body-secondary fw-normal">(required)</em>
        </>
      ),
      type: 'String',
      description: 'Confirmation of the new password.',
    },
  ]

  return (
    <>
      <SectionTitle>API details</SectionTitle>
      <ApiAlert method="POST" path={`/api/collections/${name}/confirm-password-reset`} />
      <ParamTable label="Body params" rows={bodyRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </>
  )
}
