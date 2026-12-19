import {
  ActionTabs,
  ApiAlert,
  CodeTabs,
  ExpandInfo,
  FieldsInfo,
  ParamTable,
  ResponseTabs,
  SdkDocsLink,
  SectionTitle,
} from './components.jsx'
import { errorJson, getApiExampleURL, getDummyRecord } from './docsUtils.js'

export default function DocsAuthWithOTP({ collection }) {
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

        // send OTP email to the provided auth record
        const req = await pb.collection('${name}').requestOTP('test@example.com');

        // ... show a screen/popup to enter the password from the email ...

        // authenticate with the requested OTP id and the email password
        const authData = await pb.collection('${name}').authWithOTP(
            req.otpId,
            "YOUR_OTP",
        );

        // after the above you can also access the auth data from the authStore
        console.log(pb.authStore.isValid);
        console.log(pb.authStore.token);
        console.log(pb.authStore.record.id);

        // "logout"
        pb.authStore.clear();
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

        // send OTP email to the provided auth record
        final req = await pb.collection('${name}').requestOTP('test@example.com');

        // ... show a screen/popup to enter the password from the email ...

        // authenticate with the requested OTP id and the email password
        final authData = await pb.collection('${name}').authWithOTP(
            req.otpId,
            "YOUR_OTP",
        );

        // after the above you can also access the auth data from the authStore
        print(pb.authStore.isValid);
        print(pb.authStore.token);
        print(pb.authStore.record.id);

        // "logout"
        pb.authStore.clear();
      `,
      footnote: <SdkDocsLink sdk="dart" />,
    },
    {
      title: 'curl',
      language: 'bash',
      value: `
        # OTP request (sends email to the user if exists)
        curl -X POST \\
          -H 'Content-Type:application/json' \\
          -d '{ "email":"..." }' \\
          '${baseURL}/api/collections/${name}/request-otp'

        # OTP auth
        curl -X POST \\
          -H 'Content-Type:application/json' \\
          -d '{ "otpId":"...", "password":"..." }' \\
          '${baseURL}/api/collections/${name}/auth-with-otp'
      `,
    },
  ]

  return (
    <div>
      <p>Authenticate with an one-time/short-lived password (OTP).</p>
      <p>
        On successful authentication the user will be also marked as verified (if the OTP source is
        email and the user is not verified already).
      </p>
      <p>
        Note that when requesting an OTP we return an <code>otpId</code> even if a user with the
        provided email doesn&apos;t exist as a very basic enumeration protection.
      </p>
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <ActionTabs
        tabs={[
          { title: 'OTP request', content: <OtpRequest collection={collection} /> },
          { title: 'OTP auth', content: <OtpAuth collection={collection} /> },
        ]}
      />
    </div>
  )
}

function OtpRequest({ collection }) {
  const name = collection.name
  const responses = [
    {
      title: 200,
      value: JSON.stringify({ otpId: 'njvv1b1lkdbpp3m' }, null, 2),
    },
    {
      title: 400,
      value: errorJson(400, 'An error occurred while validating the submitted data.', {
        email: {
          code: 'validation_is_email',
          message: 'Must be a valid email address.',
        },
      }),
    },
    {
      title: 429,
      value: errorJson(429, "You've send too many OTP requests, please try again later."),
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
      description: 'The auth record email address to send the OTP request (if exists).',
    },
  ]

  return (
    <>
      <SectionTitle>API details</SectionTitle>
      <ApiAlert method="POST" path={`/api/collections/${name}/request-otp`} />
      <ParamTable label="Body params" rows={bodyRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </>
  )
}

function OtpAuth({ collection }) {
  const name = collection.name
  const responses = [
    {
      title: 200,
      value: JSON.stringify(
        {
          token: '...JWT...',
          record: getDummyRecord(collection),
        },
        null,
        2,
      ),
    },
    {
      title: 400,
      value: errorJson(400, 'Failed to authenticate.', {
        otpId: {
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
          <span className="font-monospace">otpId</span>{' '}
          <em className="text-body-secondary fw-normal">(required)</em>
        </>
      ),
      type: 'String',
      description: 'The id of the OTP request.',
    },
    {
      name: (
        <>
          <span className="font-monospace">password</span>{' '}
          <em className="text-body-secondary fw-normal">(required)</em>
        </>
      ),
      type: 'String',
      description: 'The one-time/short-lived password from the OTP request.',
    },
  ]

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
    <>
      <SectionTitle>API details</SectionTitle>
      <ApiAlert method="POST" path={`/api/collections/${name}/auth-with-otp`} />
      <ParamTable label="Body params" rows={bodyRows} />
      <ParamTable label="?query params" rows={queryRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </>
  )
}
