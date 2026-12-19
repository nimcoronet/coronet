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
  getApiExampleURL,
  getDummyRecord,
} from './docsUtils.js'

export default function DocsAuthWithOAuth2({ collection }) {
  const baseURL = getApiExampleURL()
  const name = collection.name

  const responses = [
    {
      title: 200,
      value: JSON.stringify(
        {
          token: '...JWT...',
          record: getDummyRecord(collection),
          meta: {
            id: 'abc123',
            name: 'John Doe',
            username: 'john.doe',
            email: 'test@example.com',
            avatarURL: 'https://example.com/avatar.png',
            accessToken: '...',
            refreshToken: '...',
            expiry: '2022-01-01 10:00:00.123Z',
            isNew: false,
            rawUser: {},
          },
        },
        null,
        2,
      ),
    },
    {
      title: 400,
      value: errorJson(400, 'An error occurred while submitting the form.', {
        provider: {
          code: 'validation_required',
          message: 'Missing required value.',
        },
      }),
    },
  ]

  const tabs = [
    {
      title: 'JS SDK',
      language: 'js',
      value: `
        import PocketBase from 'pocketbase';

        const pb = new PocketBase('${baseURL}');

        ...

        // OAuth2 authentication with a single realtime call.
        //
        // Make sure to register ${baseURL}/api/oauth2-redirect
        // as redirect url in the OAuth2 app configuration.
        const authData = await pb.collection('${name}').authWithOAuth2({ provider: 'google' });

        // OR authenticate with manual OAuth2 code exchange
        // const authData = await pb.collection('${name}').authWithOAuth2Code(...);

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
        import 'package:url_launcher/url_launcher.dart';

        final pb = PocketBase('${baseURL}');

        ...

        // OAuth2 authentication with a single realtime call.
        //
        // Make sure to register ${baseURL}/api/oauth2-redirect
        // as redirect url in the OAuth2 app configuration.
        final authData = await pb.collection('${name}').authWithOAuth2('google', (url) async {
          await launchUrl(url);
        });

        // OR authenticate with manual OAuth2 code exchange
        // final authData = await pb.collection('${name}').authWithOAuth2Code(...);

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
        # authenticate with manual OAuth2 code exchange
        curl -X POST \\
          -H 'Content-Type:application/json' \\
          -d '{ "provider":"google", "code":"OAUTH2_CODE", "codeVerifier":"...", "redirectURL":"..." }' \\
          '${baseURL}/api/collections/${name}/auth-with-oauth2'
      `,
    },
  ]

  const bodyRows = [
    {
      name: (
        <>
          <span className="font-monospace">provider</span>{' '}
          <em className="text-body-secondary fw-normal">(required)</em>
        </>
      ),
      type: 'String',
      description: 'The name of the OAuth2 client provider (eg. "google").',
    },
    {
      name: (
        <>
          <span className="font-monospace">code</span>{' '}
          <em className="text-body-secondary fw-normal">(required)</em>
        </>
      ),
      type: 'String',
      description: 'The authorization code returned from the initial request.',
    },
    {
      name: (
        <>
          <span className="font-monospace">codeVerifier</span>{' '}
          <em className="text-body-secondary fw-normal">(required)</em>
        </>
      ),
      type: 'String',
      description: 'The code verifier sent with the initial request as part of the code_challenge.',
    },
    {
      name: (
        <>
          <span className="font-monospace">redirectURL</span>{' '}
          <em className="text-body-secondary fw-normal">(required)</em>
        </>
      ),
      type: 'String',
      description: 'The redirect url sent with the initial request.',
    },
    {
      name: (
        <>
          <span className="font-monospace">createData</span>{' '}
          <em className="text-body-secondary fw-normal">(optional)</em>
        </>
      ),
      type: 'String',
      description: (
        <>
          <p className="mb-1">
            Optional data that will be used when creating the auth record on OAuth2 sign-up.
          </p>
          <p className="mb-1">
            The created auth record must comply with the same requirements and validations in the
            regular create action.
          </p>
          <p className="mb-0">
            The data can only be in JSON, aka. user uploaded files currently are not supported
            during OAuth2 sign-ups.
          </p>
        </>
      ),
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
    <div>
      <p>Authenticate with an OAuth2 provider and returns a new auth token and record data.</p>
      <p>
        For more details please check the{' '}
        <a href={DOC_LINKS.oauth2} target="_blank" rel="noopener noreferrer">
          OAuth2 integration documentation
        </a>
        .
      </p>
      <CodeTabs tabs={tabs} historyKey="pbLastSDK" className="mt-2" />
      <SectionTitle>API details</SectionTitle>
      <ApiAlert method="POST" path={`/api/collections/${name}/auth-with-oauth2`} />
      <ParamTable label="Body params" rows={bodyRows} />
      <ParamTable label="?query params" rows={queryRows} />
      <SectionTitle>Example responses</SectionTitle>
      <ResponseTabs responses={responses} />
    </div>
  )
}
